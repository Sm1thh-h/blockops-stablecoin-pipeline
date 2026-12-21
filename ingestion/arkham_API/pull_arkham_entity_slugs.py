"""Check which guessed Arkham slugs exist for the African entities in the registry.

Calls /intelligence/entity/{slug} for each guess. A 404 means no such slug (failed
requests are not charged). Prints the slugs that exist so you can add them to ENTITIES in
pull_and_load_entity_transfer_raw.py and pull_arkham_window_extras.py.

Usage:
  export ARKHAM_API_KEY=...
  python find_arkham_entity_slugs.py
"""
import os
import sys
import time

import requests

BASE_URL = "https://api.arkm.com"

# entity name -> slugs to try. Arkham usually uses the lowercase name, hyphenated.
CANDIDATES = {
    "Roqqu": ["roqqu"],
    "Paycrest": ["paycrest"],
    "Onafriq": ["onafriq", "mfs-africa"],
    "Kotani Pay": ["kotani-pay", "kotanipay"],
    "Bitnob": ["bitnob"],
    "HoneyCoin": ["honeycoin"],
    "AltCoinTrader": ["altcointrader", "altcoin-trader"],
    "ChainEX": ["chainex"],
    "OVEX": ["ovex"],
    "ZARP": ["zarp"],
    "cNGN": ["cngn", "wrappedcbdc"],
    "Blockradar": ["blockradar"],
    "Accrue": ["accrue"],
    "Mazzuma": ["mazzuma"],
    "BitSika": ["bitsika"],
    "Chipper Cash": ["chipper-cash", "chipper"],
    "Flutterwave": ["flutterwave"],
    "Afriex": ["afriex"],
}


def main():
    key = os.environ.get("ARKHAM_API_KEY")
    if not key:
        sys.exit("ARKHAM_API_KEY is not set")
    session = requests.Session()
    session.headers.update({"API-Key": key})

    found = []
    for name, slugs in CANDIDATES.items():
        for slug in slugs:
            resp = session.get(f"{BASE_URL}/intelligence/entity/{slug}", timeout=30)
            if resp.status_code == 200:
                data = resp.json()
                print(f"FOUND  {name:<14} slug={slug:<16} arkham name={data.get('name')} type={data.get('type')}")
                found.append(slug)
                break
            if resp.status_code == 429:
                time.sleep(10)
            time.sleep(1)
        else:
            print(f"none   {name}")

    print("\nAdd these to ENTITIES:")
    print(found)


if __name__ == "__main__":
    main()
