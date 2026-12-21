"""Pull daily USD reference FX rates for the study window and load to BigQuery.

Source: fawazahmed0/currency-api, a free daily snapshot of mid-market rates published
as an npm package, one version per day (2026.11.3 = the 2026-11-03 snapshot). No key.
Each day is read from jsDelivr first, then from the npm registry tarball.

The study window comes from dbt_project.yml (vars study_start_date, study_end_date).
--start / --end override it.

Loads to BigQuery by default (needs google-cloud-bigquery) and keeps a CSV copy in ./out.
--no-load writes the CSV only.

Stdlib only, apart from the BigQuery load.
"""
import argparse
import csv
import io
import json
import os
import re
import ssl
import sys
import tarfile
import time
import urllib.error
import urllib.request
from datetime import date, datetime, timedelta, timezone

PROJECT = "blockops-stablecoin-africa"
BQ_TABLE = f"{PROJECT}.raw_exchange_market.fx_reference_daily"

# Local currency per 1 USD. USDT and USDC are kept to check the 1 USD assumption.
CURRENCIES = ["ngn", "zar", "kes", "ghs", "ugx", "tzs", "egp", "usdt", "usdc"]

COLUMNS = ["rate_date", "snapshot_date", "currency", "units_per_usd", "usd_per_unit",
           "source", "source_url", "pulled_at"]

MAX_RETRIES = 3


def find_dbt_project():
    here = os.path.dirname(os.path.abspath(__file__))
    for d in [os.getcwd(), here] + [os.path.abspath(os.path.join(here, *[".."] * n)) for n in range(1, 4)]:
        p = os.path.join(d, "dbt_project.yml")
        if os.path.exists(p):
            return p
    return None


def load_study_window():
    path = find_dbt_project()
    if not path:
        return None, None
    text = open(path).read()
    start = re.search(r"study_start_date:\s*['\"]?(\d{4}-\d{2}-\d{2})", text)
    end = re.search(r"study_end_date:\s*['\"]?(\d{4}-\d{2}-\d{2})", text)
    return (start.group(1) if start else None), (end.group(1) if end else None)


def ssl_context():
    # python.org installs on macOS ship without root certs; certifi fixes that if present.
    # SSL_CERT_FILE, if set, wins (corporate proxies and the like).
    if os.environ.get("SSL_CERT_FILE"):
        return ssl.create_default_context(cafile=os.environ["SSL_CERT_FILE"])
    try:
        import certifi
        return ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        return ssl.create_default_context()


CTX = ssl_context()


def get_bytes(url):
    req = urllib.request.Request(url, headers={"User-Agent": "stablecoin-research/1.0"})
    for attempt in range(1, MAX_RETRIES + 1):
        try:
            with urllib.request.urlopen(req, timeout=60, context=CTX) as resp:
                return resp.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            if attempt == MAX_RETRIES:
                raise
        except urllib.error.URLError:
            if attempt == MAX_RETRIES:
                raise
        time.sleep(3 * attempt)
    return None


def npm_version(d):
    return f"{d.year}.{d.month}.{d.day}"


def fetch_snapshot(d):
    """Return (usd rates dict, snapshot date, url) for one day, or None."""
    v = npm_version(d)
    url = f"https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@{v}/v1/currencies/usd.min.json"
    try:
        body = get_bytes(url)
        if body:
            j = json.loads(body)
            return j["usd"], j["date"], url
    except (urllib.error.URLError, ValueError, KeyError):
        pass
    # Fallback: the same file inside the npm tarball (about 1.3 MB a day).
    url = f"https://registry.npmjs.org/@fawazahmed0/currency-api/-/currency-api-{v}.tgz"
    body = get_bytes(url)
    if not body:
        return None
    with tarfile.open(fileobj=io.BytesIO(body), mode="r:gz") as tar:
        j = json.load(tar.extractfile("package/v1/currencies/usd.json"))
    return j["usd"], j["date"], url


def write_csv(rows, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=COLUMNS)
        w.writeheader()
        w.writerows(rows)


def load_bigquery(rows):
    from google.cloud import bigquery
    client = bigquery.Client(project=PROJECT)
    client.create_dataset(BQ_TABLE.rsplit(".", 1)[0], exists_ok=True)
    types = {"rate_date": "DATE", "snapshot_date": "DATE", "units_per_usd": "FLOAT64",
             "usd_per_unit": "FLOAT64", "pulled_at": "TIMESTAMP"}
    schema = [bigquery.SchemaField(c, types.get(c, "STRING")) for c in COLUMNS]
    job = client.load_table_from_json(rows, BQ_TABLE, job_config=bigquery.LoadJobConfig(
        schema=schema, write_disposition="WRITE_APPEND"))
    job.result()
    print(f"loaded {len(rows)} rows to {BQ_TABLE}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--start", help="YYYY-MM-DD, overrides dbt_project.yml")
    ap.add_argument("--end", help="YYYY-MM-DD, overrides dbt_project.yml")
    ap.add_argument("--out", default="out")
    ap.add_argument("--no-load", action="store_true", help="write the CSV only, skip BigQuery")
    args = ap.parse_args()

    cfg_start, cfg_end = load_study_window()
    start_s, end_s = args.start or cfg_start, args.end or cfg_end
    if not (start_s and end_s):
        sys.exit("No study window: run from the dbt repo, or pass --start and --end.")
    start, end = date.fromisoformat(start_s), date.fromisoformat(end_s)
    pulled_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"window {start} to {end}")

    rows, missing = [], []
    d = start
    while d <= end:
        snap = fetch_snapshot(d)
        if not snap:
            missing.append(d.isoformat())
        else:
            rates, snap_date, url = snap
            for c in CURRENCIES:
                if c not in rates:
                    continue
                r = float(rates[c])
                rows.append({
                    "rate_date": d.isoformat(), "snapshot_date": snap_date,
                    "currency": c.upper(), "units_per_usd": r,
                    "usd_per_unit": 1 / r if r else None,
                    "source": "fawazahmed0_currency_api", "source_url": url,
                    "pulled_at": pulled_at,
                })
        print(f"  {d}: {'ok' if snap else 'missing'}")
        d += timedelta(days=1)

    out = os.path.join(args.out, f"fx_reference_daily_{start}_{end}.csv")
    write_csv(rows, out)
    if missing:
        print("days with no snapshot: " + ", ".join(missing))
    print(f"wrote {len(rows)} rows to {out}")
    if not args.no_load and rows:
        load_bigquery(rows)


if __name__ == "__main__":
    main()
