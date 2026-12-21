"""Pull daily stablecoin trading volume from exchange market-data APIs.

Sources:
  valr       public price buckets (no key)
  quidax     public k-line (no key). Only the latest 300 hourly candles (about 12 days)
             are served, so Quidax can't cover a past window. Complete recent days go to
             a separate quidax_recent CSV as a run-rate check.
  luno       candles (needs a free Luno API key: LUNO_API_KEY_ID, LUNO_API_KEY_SECRET)
  binance    public klines from data-api.binance.vision (no key)
  coingecko  whole-exchange volume in BTC, converted to USD (no key needed; a demo key in
             COINGECKO_API_KEY is used if set). Last 365 days only.

The study window comes from dbt_project.yml (vars study_start_date, study_end_date),
the same place the dbt models and the Arkham pull read it from. --start / --end
override it for a one-off run.

Loads the rows to BigQuery (needs google-cloud-bigquery) and keeps a CSV copy in ./out.
--no-load skips BigQuery and only writes the CSV.

Stdlib only, apart from the optional BigQuery load.
"""
import argparse
import base64
import csv
import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone

PROJECT = "blockops-stablecoin-africa"
BQ_TABLE = f"{PROJECT}.raw_exchange_market.exchange_daily_volume"

STABLES = {"USDT", "USDC"}
# Fiat legs in scope. ZARU (Luno) and CNGN (Quidax) are tokenised ZAR / NGN, kept
# under their own symbol in base/quote but mapped to the fiat in the fiat column.
FIATS = {"NGN", "ZAR", "KES", "GHS", "UGX", "TZS", "EGP", "USD"}
FIAT_ALIASES = {"ZARU": "ZAR", "CNGN": "NGN"}

# "yellow" is Yellow PRO. Quidax and Busha are not listed on CoinGecko.
COINGECKO_EXCHANGES = ["binance", "valr", "luno", "yellow"]
COINGECKO_DAYS = [30, 90, 180, 365]

SLEEP_SECONDS = 0.5
MAX_RETRIES = 3

COLUMNS = [
    "source", "exchange", "pair", "base", "quote", "stablecoin", "fiat", "pair_type",
    "activity_date", "base_volume", "quote_volume", "stablecoin_volume",
    "volume_usd", "trade_count", "close_price", "volume_method", "pulled_at",
]


# ---------- study window ----------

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


# ---------- http ----------

def ssl_context():
    # python.org installs on macOS ship without root certs; certifi fixes that if present.
    try:
        import certifi
        return ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        return ssl.create_default_context()


CTX = ssl_context()


def get_json(url, params=None, headers=None):
    if params:
        url = url + "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"User-Agent": "stablecoin-research/1.0", **(headers or {})})
    for attempt in range(1, MAX_RETRIES + 1):
        try:
            with urllib.request.urlopen(req, timeout=60, context=CTX) as resp:
                return json.loads(resp.read().decode())
        except urllib.error.HTTPError as e:
            body = e.read().decode(errors="replace")[:300]
            if e.code == 429 or e.code >= 500:
                time.sleep(5 * attempt)
                continue
            raise RuntimeError(f"HTTP {e.code} for {url}: {body}")
        except urllib.error.URLError as e:
            if attempt == MAX_RETRIES:
                raise RuntimeError(f"network error for {url}: {e.reason}")
            time.sleep(3 * attempt)
    raise RuntimeError(f"gave up after {MAX_RETRIES} tries: {url}")


# ---------- helpers ----------

def classify(base, quote):
    """Return (stablecoin, fiat, pair_type) or None if the pair is out of scope."""
    b, q = base.upper(), quote.upper()
    bf, qf = FIAT_ALIASES.get(b, b), FIAT_ALIASES.get(q, q)
    if b in STABLES and q in STABLES:
        return b, "USD", "stable_to_stable"
    if b in STABLES and qf in FIATS:
        return b, qf, "stable_to_fiat"
    if q in STABLES and bf in FIATS:
        return q, bf, "stable_to_fiat"
    return None


def make_row(source, exchange, pair, base, quote, day, base_vol, quote_vol,
             trade_count, close, method, pulled_at):
    stable, fiat, pair_type = classify(base, quote)
    stable_vol = base_vol if base.upper() in STABLES else quote_vol
    return {
        "source": source, "exchange": exchange, "pair": pair,
        "base": base.upper(), "quote": quote.upper(),
        "stablecoin": stable, "fiat": fiat, "pair_type": pair_type,
        "activity_date": day.isoformat(),
        "base_volume": base_vol, "quote_volume": quote_vol,
        "stablecoin_volume": stable_vol,
        # USDT/USDC taken at 1 USD. Good enough for volume shares; not for depeg days.
        "volume_usd": stable_vol,
        "trade_count": trade_count, "close_price": close,
        "volume_method": method, "pulled_at": pulled_at,
    }


def daterange(start, end):
    d = start
    while d <= end:
        yield d
        d += timedelta(days=1)


def epoch(d):
    return int(datetime(d.year, d.month, d.day, tzinfo=timezone.utc).timestamp())


def to_day(ts):
    if ts > 1e12:
        ts = ts / 1000
    return datetime.fromtimestamp(ts, tz=timezone.utc).date()


# ---------- sources ----------

def pull_valr(start, end, pulled_at, log):
    pairs = get_json("https://api.valr.com/v1/public/pairs")
    rows = []
    for p in pairs:
        if p.get("currencyPairType", "SPOT") != "SPOT":
            continue
        base, quote = p["baseCurrency"], p["quoteCurrency"]
        if not classify(base, quote):
            continue
        sym = p["symbol"]
        # startTime/endTime are epoch seconds here; max 300 buckets per call.
        data = get_json(f"https://api.valr.com/v1/public/{sym}/buckets", {
            "periodSeconds": 86400,
            "startTime": epoch(start),
            "endTime": epoch(end + timedelta(days=1)) - 1,
            "includeEmpty": "true",
        })
        n = 0
        for b in data:
            day = datetime.fromisoformat(b["startTime"].replace("Z", "+00:00")).date()
            if not (start <= day <= end):
                continue
            rows.append(make_row("exchange_api", "valr", sym, base, quote, day,
                                 float(b.get("volume") or 0), float(b.get("quoteVolume") or 0),
                                 None, b.get("close"), "valr_daily_bucket", pulled_at))
            n += 1
        log.append(f"valr {sym}: {n} days")
        time.sleep(SLEEP_SECONDS)
    return rows


def pull_quidax(start, end, pulled_at, log):
    base_url = "https://openapi.quidax.io/exchange-open-api/api/v1"
    tickers = get_json(f"{base_url}/markets/tickers").get("data", {})
    known = sorted(STABLES | FIATS | set(FIAT_ALIASES), key=len, reverse=True)
    rows, recent = [], []
    for market in tickers:
        m = market.upper()
        base = next((s for s in known if m.startswith(s) and m[len(s):] in known), None)
        if not base:
            continue
        quote = m[len(base):]
        if not classify(base, quote):
            continue
        # Only period=60 (or shorter) returns data, capped at the latest 300 candles;
        # the timestamp param is ignored. Rows are
        # [timestamp_ms, open, close, high, low, volume], volume in the base currency.
        data = get_json(f"{base_url}/markets/{market}/k", {"period": 60, "limit": 300}).get("data") or []
        agg = defaultdict(lambda: [0.0, 0.0, None, 0])
        for c in sorted(data, key=lambda c: c[0]):
            day = to_day(float(c[0]))
            vol, close = float(c[5]), float(c[2])
            agg[day][0] += vol
            agg[day][1] += vol * close
            agg[day][2] = close
            agg[day][3] += 1
        in_window = 0
        for day in sorted(agg):
            bv, qv, close, hours = agg[day]
            # The first and last day of the 300-hour span are usually cut off.
            if hours < 24 and day in (min(agg), max(agg)):
                continue
            row = make_row("exchange_api", "quidax", market, base, quote, day, bv, qv,
                           None, close, "quidax_hourly_kline_vol_x_close", pulled_at)
            if start <= day <= end:
                rows.append(row)
                in_window += 1
            else:
                recent.append(row)
        log.append(f"quidax {market}: {in_window} days in window, {len(agg)} days served "
                   f"({min(agg) if agg else '-'} to {max(agg) if agg else '-'})")
        time.sleep(SLEEP_SECONDS)
    QUIDAX_RECENT.extend(recent)
    return rows


QUIDAX_RECENT = []


def pull_luno(start, end, pulled_at, log):
    key_id, secret = os.environ.get("LUNO_API_KEY_ID"), os.environ.get("LUNO_API_KEY_SECRET")
    if not (key_id and secret):
        log.append("luno: skipped, LUNO_API_KEY_ID / LUNO_API_KEY_SECRET not set")
        return []
    auth = {"Authorization": "Basic " + base64.b64encode(f"{key_id}:{secret}".encode()).decode()}
    markets = get_json("https://api.luno.com/api/exchange/1/markets").get("markets", [])
    rows = []
    for mk in markets:
        base, quote = mk["base_currency"], mk["counter_currency"]
        if not classify(base, quote):
            continue
        pair = mk["market_id"]
        # Hourly candles, max 1000 per call: enough for about 41 days.
        candles = []
        since = epoch(start) * 1000
        stop = epoch(end + timedelta(days=1)) * 1000
        while since < stop:
            batch = get_json("https://api.luno.com/api/exchange/1/candles",
                             {"pair": pair, "since": since, "duration": 3600}, auth).get("candles") or []
            if not batch:
                break
            candles += batch
            since = int(batch[-1]["timestamp"]) + 3600 * 1000
            if len(batch) < 1000:
                break
            time.sleep(SLEEP_SECONDS)
        agg = defaultdict(lambda: [0.0, 0.0, None])
        for c in candles:
            day = to_day(int(c["timestamp"]))
            if not (start <= day <= end):
                continue
            vol, close = float(c["volume"]), float(c["close"])
            agg[day][0] += vol
            agg[day][1] += vol * close
            agg[day][2] = close
        for day in sorted(agg):
            bv, qv, close = agg[day]
            rows.append(make_row("exchange_api", "luno", pair, base, quote, day, bv, qv,
                                 None, close, "luno_hourly_candle_vol_x_close", pulled_at))
        log.append(f"luno {pair}: {len(agg)} days")
        time.sleep(SLEEP_SECONDS)
    return rows


def pull_binance(start, end, pulled_at, log):
    base_url = "https://data-api.binance.vision/api/v3"
    info = get_json(f"{base_url}/exchangeInfo")
    rows = []
    for s in info.get("symbols", []):
        base, quote = s["baseAsset"], s["quoteAsset"]
        c = classify(base, quote)
        # Stable-to-stable and USD books on Binance are global, so only African fiat legs.
        if not c or c[1] == "USD":
            continue
        sym = s["symbol"]
        data = get_json(f"{base_url}/klines", {
            "symbol": sym, "interval": "1d",
            "startTime": epoch(start) * 1000,
            "endTime": epoch(end + timedelta(days=1)) * 1000 - 1,
            "limit": 1000,
        })
        n = 0
        for k in data:
            day = to_day(int(k[0]))
            if start <= day <= end:
                rows.append(make_row("exchange_api", "binance", sym, base, quote, day,
                                     float(k[5]), float(k[7]), int(k[8]), k[4],
                                     "binance_daily_kline", pulled_at))
                n += 1
        log.append(f"binance {sym} ({s.get('status')}): {n} days")
        time.sleep(SLEEP_SECONDS)
    if not any(r for r in rows):
        log.append("binance: no USDT/USDC pair against an in-scope fiat is listed")
    return rows


def pull_coingecko(start, end, pulled_at, log):
    key = os.environ.get("COINGECKO_API_KEY")
    hdr = {"x-cg-demo-api-key": key} if key else {}
    need = (datetime.now(timezone.utc).date() - start).days + 1
    days = next((d for d in COINGECKO_DAYS if d >= need), None)
    if days is None:
        log.append(f"coingecko: window starts {need} days ago, past the 365-day demo limit")
        return []
    btc = get_json("https://api.coingecko.com/api/v3/coins/bitcoin/market_chart",
                   {"vs_currency": "usd", "days": days, "interval": "daily"}, hdr)
    btc_usd = {to_day(int(t)): float(p) for t, p in btc.get("prices", [])}
    rows = []
    for ex in COINGECKO_EXCHANGES:
        try:
            data = get_json(f"https://api.coingecko.com/api/v3/exchanges/{ex}/volume_chart",
                            {"days": days}, hdr)
        except RuntimeError as e:
            log.append(f"coingecko {ex}: {e}")
            continue
        n = 0
        for t, v in data:
            # Daily points are stamped 00:00 UTC. Whether that is the 24h before or after
            # is not documented, so treat days as +/- 1 and use monthly totals only.
            day = to_day(int(t))
            if not (start <= day <= end):
                continue
            vol_btc = float(v)
            price = btc_usd.get(day)
            rows.append({
                "source": "coingecko", "exchange": ex, "pair": "ALL", "base": "ALL",
                "quote": "ALL", "stablecoin": "ALL", "fiat": "ALL", "pair_type": "whole_exchange",
                "activity_date": day.isoformat(), "base_volume": vol_btc, "quote_volume": None,
                "stablecoin_volume": None,
                "volume_usd": vol_btc * price if price else None,
                "trade_count": None, "close_price": price,
                "volume_method": "coingecko_volume_chart_btc_x_btcusd", "pulled_at": pulled_at,
            })
            n += 1
        log.append(f"coingecko {ex}: {n} days")
        time.sleep(2)
    return rows


SOURCES = {
    "valr": pull_valr,
    "quidax": pull_quidax,
    "luno": pull_luno,
    "binance": pull_binance,
    "coingecko": pull_coingecko,
}


# ---------- output ----------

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
    num = {"base_volume", "quote_volume", "stablecoin_volume", "volume_usd", "close_price"}
    schema = []
    for c in COLUMNS:
        if c in num:
            t = "FLOAT64"
        elif c == "trade_count":
            t = "INT64"
        elif c == "activity_date":
            t = "DATE"
        elif c == "pulled_at":
            t = "TIMESTAMP"
        else:
            t = "STRING"
        schema.append(bigquery.SchemaField(c, t))
    clean = [{k: (float(v) if k in num and v not in (None, "") else v) for k, v in r.items()} for r in rows]
    job = client.load_table_from_json(clean, BQ_TABLE, job_config=bigquery.LoadJobConfig(
        schema=schema, write_disposition="WRITE_APPEND"))
    job.result()
    print(f"loaded {len(rows)} rows to {BQ_TABLE}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--start", help="YYYY-MM-DD, overrides dbt_project.yml")
    ap.add_argument("--end", help="YYYY-MM-DD, overrides dbt_project.yml")
    ap.add_argument("--sources", default=",".join(SOURCES),
                    help="comma list from: " + ",".join(SOURCES))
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

    rows, log = [], []
    for name in [s.strip() for s in args.sources.split(",") if s.strip()]:
        if name not in SOURCES:
            sys.exit(f"unknown source {name}")
        print(f"pulling {name} ...")
        try:
            got = SOURCES[name](start, end, pulled_at, log)
        except RuntimeError as e:
            log.append(f"{name}: FAILED, {e}")
            got = []
        rows += got
        print(f"  {len(got)} rows")

    expected = (end - start).days + 1
    days_by_pair = defaultdict(set)
    for r in rows:
        days_by_pair[(r["exchange"], r["pair"])].add(r["activity_date"])
    short = [f"{ex} {p}: {len(d)}/{expected} days" for (ex, p), d in days_by_pair.items() if len(d) < expected]

    out = os.path.join(args.out, f"exchange_daily_volume_{start}_{end}.csv")
    write_csv(rows, out)
    with open(os.path.join(args.out, f"pull_log_{start}_{end}.txt"), "w") as f:
        f.write("\n".join(log + ["", "pairs with missing days (no trades, or no data):"] + short) + "\n")

    if QUIDAX_RECENT:
        rp = os.path.join(args.out, f"quidax_recent_daily_volume_{pulled_at[:10]}.csv")
        write_csv(QUIDAX_RECENT, rp)
        log.append(f"quidax: {len(QUIDAX_RECENT)} recent rows outside the window written to {rp}")

    print("\n".join(log))
    if short:
        print("pairs with missing days:\n  " + "\n  ".join(short))
    print(f"wrote {len(rows)} rows to {out}")
    if not args.no_load and rows:
        load_bigquery(rows)


if __name__ == "__main__":
    main()