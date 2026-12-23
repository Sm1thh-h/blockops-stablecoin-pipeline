"""Pull extra Arkham data for the study window and load it to BigQuery.

Two parts, run either or both:
  balances        daily USDT and USDC holdings per entity and chain
                  (/portfolio/timeSeries/entity/{entity}), kept for the study window only.
                  Loads raw_arkham.entity_balance_daily.
  counterparties  who each entity sent USDT/USDC to and received it from during the window
                  (/counterparties/entity/{entity} with timeGte/timeLte).
                  Loads raw_arkham.entity_counterparties_window.

The window comes from dbt_project.yml. Raw responses are saved to arkham_raw_backup first,
so a failed load does not cost credits again. Rerunning for the same window replaces the
rows for the same entities.

Usage:
  export ARKHAM_API_KEY=...
  python pull_arkham_window_extras.py --dry-run
  python pull_arkham_window_extras.py balances counterparties
  python pull_arkham_window_extras.py balances --no-load      (backup files only)
  python pull_arkham_window_extras.py counterparties --from-backup
      (no API calls: reloads counterparties from the newest backup file per entity and flow)

Credit costs for these two endpoints are not on Arkham's docs pages. Check your credit
balance before and after a small run (one entity) to see what they cost.
"""
import glob
import json
import os
import sys
import time
from datetime import datetime, timezone, date

import requests
import yaml

BASE_URL = "https://api.arkm.com"
AUTH_HEADER_NAME = "API-Key"

PROJECT = "blockops-stablecoin-africa"
BALANCE_TABLE = f"{PROJECT}.raw_arkham.entity_balance_daily"
COUNTERPARTY_TABLE = f"{PROJECT}.raw_arkham.entity_counterparties_window"
BACKUP_DIR = "arkham_raw_backup"

# Arkham entity slugs. Add more once you have found them on intel.arkm.com.
ENTITIES = ["valr", "luno", "quidax", "busha", "yellow-card"]
# CoinGecko pricing ids that Arkham uses for the tokens
TOKENS = {"tether": "USDT", "usd-coin": "USDC"}
COUNTERPARTY_FLOWS = ["in", "out"]
COUNTERPARTY_LIMIT = 200

SLEEP_SECONDS = 1.3   # counterparties is limited to 1 request a second
MAX_RETRIES = 3


def load_study_window():
    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, "..", "..", "dbt_project.yml")) as f:
        dbt_vars = yaml.safe_load(f)["vars"]
    return (date.fromisoformat(str(dbt_vars["study_start_date"])),
            date.fromisoformat(str(dbt_vars["study_end_date"])))


STUDY_START, STUDY_END = load_study_window()


def to_ms(d, end_of_day=False):
    dt = datetime(d.year, d.month, d.day, tzinfo=timezone.utc)
    ms = int(dt.timestamp() * 1000)
    return ms + 86_399_999 if end_of_day else ms


def fetch(session, path, params):
    for attempt in range(1, MAX_RETRIES + 1):
        resp = session.get(BASE_URL + path, params=params, timeout=90)
        if resp.status_code == 200:
            return resp.json()
        if resp.status_code in (429, 500, 502, 503, 504):
            wait = 5 * attempt
            print(f"    HTTP {resp.status_code}, retrying in {wait}s (attempt {attempt})")
            time.sleep(wait)
            continue
        raise RuntimeError(f"HTTP {resp.status_code}: {resp.text[:300]}")
    raise RuntimeError("gave up after retries")


def parse_day(key):
    # day keys come back as a unix timestamp (seconds or ms) or as an ISO string
    s = str(key)
    if s.isdigit():
        n = int(s)
        if n > 10_000_000_000:
            n //= 1000
        return datetime.fromtimestamp(n, timezone.utc).date()
    return datetime.fromisoformat(s.replace("Z", "+00:00")).date()


# ---------- balances ----------

def flatten_balances(entity, pricing_id, data, pulled_at):
    """{day: {chain: {pricing_id: {...}}}} -> one row per day and chain, window days only."""
    rows = []
    for day_key, chains in (data or {}).items():
        day = parse_day(day_key)
        if not (STUDY_START <= day <= STUDY_END):
            continue
        for chain, tokens in (chains or {}).items():
            tok = (tokens or {}).get(pricing_id)
            if not tok:
                continue
            rows.append({
                "entity_slug": entity,
                "balance_date": day.isoformat(),
                "chain": chain,
                "pricing_id": pricing_id,
                "symbol": TOKENS[pricing_id],
                "balance": tok.get("balance"),
                "balance_usd": tok.get("usd"),
                "price_usd": tok.get("price"),
                "pulled_at": pulled_at,
            })
    return rows


def pull_balances(session, stamp):
    rows, failures = [], []
    for entity in ENTITIES:
        for pricing_id in TOKENS:
            path = f"/portfolio/timeSeries/entity/{entity}"
            try:
                data = fetch(session, path, {"pricingId": pricing_id})
            except Exception as exc:
                print(f"  FAILED balances {entity} {pricing_id}: {exc}")
                failures.append((entity, pricing_id))
                time.sleep(SLEEP_SECONDS)
                continue
            with open(os.path.join(BACKUP_DIR, f"{entity}_portfolio_timeseries_{pricing_id}_{stamp}.json"), "w") as f:
                json.dump(data, f)
            pulled_at = datetime.now(timezone.utc).isoformat()
            new = flatten_balances(entity, pricing_id, data, pulled_at)
            days = len({r["balance_date"] for r in new})
            print(f"  balances {entity:<12} {TOKENS[pricing_id]} -> {len(new)} rows, {days} days in window")
            rows += new
            time.sleep(SLEEP_SECONDS)
    return rows, failures


# ---------- counterparties ----------

def flatten_counterparties(entity, query_flow, data, pulled_at):
    """{chain: [counterparty, ...]} -> one row per counterparty address."""
    rows = []
    for chain, items in (data or {}).items():
        for cp in items or []:
            addr = cp.get("address") or {}
            ent = addr.get("arkhamEntity") or {}
            label = addr.get("arkhamLabel") or {}
            rows.append({
                "entity_slug": entity,
                "window_start": STUDY_START.isoformat(),
                "window_end": STUDY_END.isoformat(),
                "query_flow": query_flow,
                "chain": chain,
                "counterparty_address": addr.get("address"),
                "counterparty_entity_id": ent.get("id"),
                "counterparty_entity_name": ent.get("name"),
                "counterparty_entity_type": ent.get("type"),
                "counterparty_label": label.get("name"),
                # exchange that owns a deposit address (e.g. "bybit"); Arkham sets this
                # on deposit addresses that have no arkhamEntity
                "counterparty_deposit_service": addr.get("depositServiceID"),
                "counterparty_is_user_address": addr.get("isUserAddress"),
                "usd": cp.get("usd"),
                "transaction_count": cp.get("transactionCount"),
                "flow": cp.get("flow"),
                "pulled_at": pulled_at,
            })
    return rows


def pull_counterparties(session, stamp):
    rows, failures = [], []
    for entity in ENTITIES:
        for flow in COUNTERPARTY_FLOWS:
            params = {
                "flow": flow,
                "tokens": ",".join(TOKENS),
                "timeGte": to_ms(STUDY_START),
                "timeLte": to_ms(STUDY_END, end_of_day=True),
                "limit": COUNTERPARTY_LIMIT,
            }
            try:
                data = fetch(session, f"/counterparties/entity/{entity}", params)
            except Exception as exc:
                print(f"  FAILED counterparties {entity} {flow}: {exc}")
                failures.append((entity, flow))
                time.sleep(SLEEP_SECONDS)
                continue
            with open(os.path.join(BACKUP_DIR, f"{entity}_counterparties_{flow}_{STUDY_START}_{STUDY_END}_{stamp}.json"), "w") as f:
                json.dump({"params": params, "data": data}, f)
            new = flatten_counterparties(entity, flow, data, datetime.now(timezone.utc).isoformat())
            print(f"  counterparties {entity:<12} {flow:<3} -> {len(new)} rows")
            rows += new
            time.sleep(SLEEP_SECONDS)
    return rows, failures


def counterparties_from_backup():
    """Rebuild counterparty rows from the newest saved response per entity and flow."""
    rows, missing = [], []
    for entity in ENTITIES:
        for flow in COUNTERPARTY_FLOWS:
            files = sorted(glob.glob(os.path.join(
                BACKUP_DIR, f"{entity}_counterparties_{flow}_{STUDY_START}_{STUDY_END}_*.json")))
            if not files:
                missing.append((entity, flow))
                continue
            with open(files[-1]) as f:
                data = json.load(f)["data"]
            stamp = files[-1].rsplit("_", 1)[1].removesuffix(".json")
            pulled_at = datetime.strptime(stamp, "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc).isoformat()
            new = flatten_counterparties(entity, flow, data, pulled_at)
            print(f"  backup {os.path.basename(files[-1])} -> {len(new)} rows")
            rows += new
    return rows, missing


# ---------- BigQuery ----------

BALANCE_SCHEMA = [
    ("entity_slug", "STRING"), ("balance_date", "DATE"), ("chain", "STRING"),
    ("pricing_id", "STRING"), ("symbol", "STRING"), ("balance", "FLOAT64"),
    ("balance_usd", "FLOAT64"), ("price_usd", "FLOAT64"), ("pulled_at", "TIMESTAMP"),
]
COUNTERPARTY_SCHEMA = [
    ("entity_slug", "STRING"), ("window_start", "DATE"), ("window_end", "DATE"),
    ("query_flow", "STRING"), ("chain", "STRING"), ("counterparty_address", "STRING"),
    ("counterparty_entity_id", "STRING"), ("counterparty_entity_name", "STRING"),
    ("counterparty_entity_type", "STRING"), ("counterparty_label", "STRING"),
    ("counterparty_deposit_service", "STRING"), ("counterparty_is_user_address", "BOOL"),
    ("usd", "FLOAT64"), ("transaction_count", "INT64"), ("flow", "STRING"),
    ("pulled_at", "TIMESTAMP"),
]


def load(client, table, schema, rows, delete_sql, entities):
    from google.cloud import bigquery
    client.create_dataset(table.rsplit(".", 1)[0], exists_ok=True)
    fields = [bigquery.SchemaField(n, t) for n, t in schema]
    try:
        client.get_table(table)
        # rerun for the same window replaces the rows for these entities
        client.query(
            delete_sql.format(table=table),
            job_config=bigquery.QueryJobConfig(query_parameters=[
                bigquery.ArrayQueryParameter("entities", "STRING", entities),
                bigquery.ScalarQueryParameter("start", "DATE", STUDY_START),
                bigquery.ScalarQueryParameter("end", "DATE", STUDY_END),
            ]),
        ).result()
    except Exception as exc:
        if "Not found" not in str(exc):
            raise
    job = client.load_table_from_json(rows, table, job_config=bigquery.LoadJobConfig(
        schema=fields, write_disposition="WRITE_APPEND",
        # lets new columns be added to a table that already exists
        schema_update_options=[bigquery.SchemaUpdateOption.ALLOW_FIELD_ADDITION]))
    job.result()
    print(f"loaded {len(rows)} rows to {table}")


BALANCE_DELETE = """
    delete from `{table}`
    where entity_slug in unnest(@entities)
      and balance_date between @start and @end
"""
COUNTERPARTY_DELETE = """
    delete from `{table}`
    where entity_slug in unnest(@entities)
      and window_start = @start and window_end = @end
"""


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    parts = [p for p in args if p in ("balances", "counterparties")] or ["balances", "counterparties"]
    calls = 0
    if "balances" in parts:
        calls += len(ENTITIES) * len(TOKENS)
    if "counterparties" in parts:
        calls += len(ENTITIES) * len(COUNTERPARTY_FLOWS)
    print(f"Study window {STUDY_START} to {STUDY_END}")

    if "--from-backup" in sys.argv:
        rows, missing = counterparties_from_backup()
        if missing:
            print(f"no backup file for: {missing}")
        if "--dry-run" in sys.argv or "--no-load" in sys.argv or not rows:
            return
        from google.cloud import bigquery
        client = bigquery.Client(project=PROJECT)
        loaded = sorted({r["entity_slug"] for r in rows})
        load(client, COUNTERPARTY_TABLE, COUNTERPARTY_SCHEMA, rows, COUNTERPARTY_DELETE, loaded)
        return

    print(f"{', '.join(parts)}: {calls} calls for {len(ENTITIES)} entities")
    if "--dry-run" in sys.argv:
        return

    api_key = os.environ.get("ARKHAM_API_KEY")
    if not api_key:
        sys.exit("ARKHAM_API_KEY is not set")
    if input(f"Make {calls} Arkham calls? Type yes: ").strip().lower() != "yes":
        sys.exit("Cancelled")

    os.makedirs(BACKUP_DIR, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    session = requests.Session()
    session.headers.update({AUTH_HEADER_NAME: api_key})

    results = {}
    if "balances" in parts:
        results["balances"] = pull_balances(session, stamp)
    if "counterparties" in parts:
        results["counterparties"] = pull_counterparties(session, stamp)

    for name, (_, failures) in results.items():
        if failures:
            print(f"{name}: {len(failures)} calls failed and are not loaded: {failures}")

    if "--no-load" in sys.argv:
        print(f"Not loaded (--no-load). Raw files are in {BACKUP_DIR}")
        return

    from google.cloud import bigquery
    client = bigquery.Client(project=PROJECT)
    if results.get("balances") and results["balances"][0]:
        load(client, BALANCE_TABLE, BALANCE_SCHEMA, results["balances"][0], BALANCE_DELETE, ENTITIES)
    if results.get("counterparties") and results["counterparties"][0]:
        load(client, COUNTERPARTY_TABLE, COUNTERPARTY_SCHEMA, results["counterparties"][0], COUNTERPARTY_DELETE, ENTITIES)


if __name__ == "__main__":
    main()