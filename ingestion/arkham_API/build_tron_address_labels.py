#!/usr/bin/env python3
"""Build tron_address_labels.csv from scratch using the Arkham API.

Your key stays on your machine:
    export ARKHAM_API_KEY=your_key
    python3 build_tron_address_labels.py                 # writes ./tron_address_labels.csv
    python3 build_tron_address_labels.py out.csv --days 30 --pages 4

Standard library only (no pip install).

How it works, per entity in ENTITIES:
  1. GET /intelligence/entity/{slug}  -> checks the Arkham slug exists (prints MISSING if not).
  2. GET /transfers (base=slug, chains=tron, USDT+USDC, last N days) -> every Tron address
     that Arkham attributes to that entity in those transfers. confidence = medium.
  3. GET /intelligence/entity_predictions/{slug} -> Arkham's *predicted* addresses on Tron.
     confidence = low, label_source says "prediction". Turn off with --no-predictions.
Plus a few fixed anchor rows (USDT/USDC contracts, null address, Paycrest Gateway) with their sources.

Output columns match the existing seed:
  address_base58,address_hex,entity_name,entity_type,region,label_source,confidence
Also writes tron_entity_report.csv: per-entity status and address counts, so gaps are visible.

Arkham rate limits: /transfers is a "heavy" endpoint (1 request/second); the script sleeps to respect it.
Arkham slugs below are best guesses; if one prints MISSING, look the entity up on intel.arkm.com
and fix the slug in ENTITIES.
"""
import argparse, csv, hashlib, json, sys, time, os
import urllib.request, urllib.parse, urllib.error

BASE = "https://api.arkm.com"

# macOS python.org installs often lack root certificates; use certifi's bundle when available.
import ssl
try:
    import certifi
    SSL_CTX = ssl.create_default_context(cafile=certifi.where())
except ImportError:
    SSL_CTX = ssl.create_default_context()


# slug -> (entity_name, entity_type, region)
ENTITIES = {
    # African
    "valr": ("VALR", "exchange", "african"),
    "luno": ("Luno", "exchange", "african"),
    "quidax": ("Quidax", "exchange", "african"),
    "busha": ("Busha", "exchange", "african"),
    "roqqu": ("Roqqu", "exchange", "african"),
    "yellow-card": ("Yellow Card", "payment_provider", "african"),
    "paycrest": ("Paycrest", "payment_provider", "african"),
    "bitnob": ("Bitnob", "payment_provider", "african"),
    "kotani-pay": ("Kotani Pay", "payment_provider", "african"),
    "chipper-cash": ("Chipper Cash", "payment_provider", "african"),
    "ovex": ("OVEX", "exchange", "african"),
    "altcointrader": ("AltCoinTrader", "exchange", "african"),
    "chainex": ("ChainEX", "exchange", "african"),
    # Foreign counterparties (largest Tron USDT venues)
    "binance": ("Binance", "exchange", "foreign"),
    "okx": ("OKX", "exchange", "foreign"),
    "htx": ("HTX", "exchange", "foreign"),
    "bybit": ("Bybit", "exchange", "foreign"),
    "kucoin": ("KuCoin", "exchange", "foreign"),
    "bitget": ("Bitget", "exchange", "foreign"),
    "gate-io": ("Gate", "exchange", "foreign"),
    "mexc": ("MEXC", "exchange", "foreign"),
    "tether": ("Tether", "issuer", "foreign"),
}

ANCHORS = [
    ("T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb", "Null address", "mint_burn", "n/a", "Tron zero address (41 + 20 zero bytes)", "high"),
    ("TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t", "Tether", "issuer", "foreign", "USDT TRC-20 token contract (issuer-published)", "high"),
    ("TEkxiTehnzSmSe2XqrBj4w32RUN966rdz8", "Circle", "issuer", "foreign", "USDC TRC-20 token contract (Circle ended Tron support Feb 2024)", "high"),
    ("THyFP5ST9YyLZn6EzjKjFhZti6aKPgEXNU", "Paycrest", "payment_provider", "african", "Paycrest Gateway proxy; github.com/paycrest/contracts README", "high"),
]

B58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def to_hex(addr):
    """Base58check-decode a Tron address to 41-prefixed lowercase hex; None if invalid."""
    try:
        n = 0
        for c in addr:
            n = n * 58 + B58.index(c)
        raw = n.to_bytes(25, "big")
    except (ValueError, OverflowError):
        return None
    body, chk = raw[:21], raw[21:]
    if body[0] != 0x41 or hashlib.sha256(hashlib.sha256(body).digest()).digest()[:4] != chk:
        return None
    return body.hex()


class Arkham:
    def __init__(self, key):
        self.key = key

    def get(self, path, params=None, heavy=False):
        url = BASE + path + ("?" + urllib.parse.urlencode(params) if params else "")
        last = ""
        for attempt in range(1, 7):
            req = urllib.request.Request(url, headers={"API-Key": self.key, "Accept": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=90, context=SSL_CTX) as r:
                    data = json.load(r)
                time.sleep(1.1 if heavy else 0.1)
                return data
            except urllib.error.HTTPError as e:
                if e.code == 404:
                    return None
                last = f"HTTP {e.code}: {e.read().decode()[:200]}"
                if e.code in (429, 500, 502, 503, 504):
                    time.sleep(10 * attempt)
                    continue
                raise RuntimeError(f"{last} on {path}")
            except (urllib.error.URLError, TimeoutError) as e:
                last = str(e)
                time.sleep(10 * attempt)
        raise RuntimeError(f"Gave up on {path} after retries ({last})")


def walk(obj):
    """Yield every dict nested anywhere in obj (Arkham response shapes vary by endpoint)."""
    if isinstance(obj, dict):
        yield obj
        for v in obj.values():
            yield from walk(v)
    elif isinstance(obj, list):
        for v in obj:
            yield from walk(v)


def from_transfers(api, slug, days, pages, size=500):
    found = set()
    for page in range(pages):
        data = api.get("/transfers", {
            "base": slug, "chains": "tron", "tokens": "tether,usd-coin", "flow": "all",
            "timeLast": f"{days}d", "limit": size, "offset": page * size,
        }, heavy=True) or {}
        transfers = data.get("transfers") or []
        for t in transfers:
            for side in ("fromAddress", "toAddress"):
                a = t.get(side) or {}
                if (a.get("arkhamEntity") or {}).get("id") == slug and a.get("chain") == "tron":
                    found.add(a["address"])
        if len(transfers) < size:
            break
    return found


def from_predictions(api, slug):
    data = api.get(f"/intelligence/entity_predictions/{slug}")
    found = set()
    for d in walk(data):
        addr, chain = d.get("address"), d.get("chain")
        if isinstance(addr, str) and addr.startswith("T") and chain in (None, "tron") and to_hex(addr):
            found.add(addr)
    return found


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", nargs="?", default="tron_address_labels.csv")
    ap.add_argument("--days", type=int, default=30, help="transfer look-back window (default 30)")
    ap.add_argument("--pages", type=int, default=4, help="pages of 500 transfers per entity (default 4)")
    ap.add_argument("--no-predictions", action="store_true")
    ap.add_argument("--only", default="", help="comma-separated slugs to run, e.g. kucoin,bitget")
    args = ap.parse_args()
    key = os.environ.get("ARKHAM_API_KEY")
    if not key:
        sys.exit("Set ARKHAM_API_KEY first (see the top of this file).")
    api = Arkham(key)

    rows, seen, report = [], {}, []

    def add(addr, name, etype, region, source, conf):
        hx = to_hex(addr)
        if not hx:
            print(f"    skipped invalid Tron address {addr}")
            return False
        if addr in seen:
            prev = seen[addr]
            if prev["entity_name"] != name:
                prev["label_source"] += f"; also attributed to {name} by {source}"
            return False
        row = dict(address_base58=addr, address_hex=hx, entity_name=name, entity_type=etype,
                   region=region, label_source=source, confidence=conf)
        rows.append(row); seen[addr] = row
        return True

    for a in ANCHORS:
        add(*a)

    only = {x.strip() for x in args.only.split(",") if x.strip()}
    for slug, (name, etype, region) in ENTITIES.items():
        if only and slug not in only:
            continue
        try:
            info = api.get(f"/intelligence/entity/{slug}")
        except RuntimeError as e:
            print(f"{slug:<14} ERROR {e}"); report.append([slug, name, region, "error", 0, 0, str(e)[:200]]); continue
        if not info:
            print(f"{slug:<14} MISSING on Arkham (fix the slug or the entity has no Arkham page)")
            report.append([slug, name, region, "missing slug", 0, 0, ""]); continue
        errs, t = [], set()
        try:
            t = from_transfers(api, slug, args.days, args.pages)
        except RuntimeError as e:
            errs.append(f"transfers: {e}")
        n_t = sum(add(a, name, etype, region, f"Arkham API transfers attribution ({slug}, last {args.days}d)", "medium") for a in sorted(t))
        n_p = 0
        if not args.no_predictions:
            try:
                p = from_predictions(api, slug) - t
                n_p = sum(add(a, name, etype, region, f"Arkham API entity prediction ({slug})", "low") for a in sorted(p))
            except RuntimeError as e:
                errs.append(f"predictions: {e}")
        status = "ok" if not errs else "partial (error)"
        print(f"{slug:<14} {n_t} attributed, {n_p} predicted" + (f"  ERROR {'; '.join(errs)[:200]}" if errs else ""))
        report.append([slug, name, region, status, n_t, n_p, "; ".join(errs)[:300]])
        write_outputs(args.out, rows, report)  # save progress after every entity

    rep = write_outputs(args.out, rows, report)
    print(f"\n{len(rows)} rows -> {args.out}\nper-entity report -> {rep}")


def write_outputs(out, rows, report):
    with open(out, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["address_base58", "address_hex", "entity_name", "entity_type",
                                          "region", "label_source", "confidence"], lineterminator="\n")
        w.writeheader(); w.writerows(rows)
    rep = os.path.join(os.path.dirname(os.path.abspath(out)), "tron_entity_report.csv")
    with open(rep, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["arkham_slug", "entity_name", "region", "status", "attributed_addresses", "predicted_addresses", "error"])
        w.writerows(report)
    return rep


if __name__ == "__main__":
    main()
