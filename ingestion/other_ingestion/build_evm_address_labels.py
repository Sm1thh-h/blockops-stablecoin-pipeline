#!/usr/bin/env python3
"""Build seeds/evm_address_labels.csv: owners of Ethereum addresses that move USDT/USDC.

    python3 build_evm_address_labels.py                          # writes ../../seeds/evm_address_labels.csv
    python3 build_evm_address_labels.py --out /tmp/labels.csv

Sources:
  1. Dune Spellbook cex_evms_addresses.sql (public GitHub file): exchange, broker, custody and
     payment-company wallets on EVM chains.
  2. The ANCHORS list below: issuers, bridges, DeFi contracts and corrections to Spellbook,
     each with its source. ANCHORS wins when both label the same address.

Same columns as tron_address_labels.csv, without the base58 column.
Standard library only, no API key needed.
"""
import argparse
import csv
import os
import re
import urllib.request

SPELLBOOK_URL = (
    "https://raw.githubusercontent.com/duneanalytics/spellbook/main/dbt_subprojects/hourly_spellbook/"
    "models/_sector/cex/addresses/chains/cex_evms_addresses.sql"
)
DEFAULT_OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "seeds", "evm_address_labels.csv")

# African firms in the Spellbook list. Everything else in it is foreign.
AFRICAN = {"Luno", "AltCoinTrader"}

# Spellbook calls every firm an exchange. These are not.
PAYMENT_PROVIDERS = {
    "Wirex", "B2BinPay", "BitPay", "CoinsPaid", "AlphaPo", "Cryptomus", "CoinPayments.net", "MoonPay",
    "Transak", "Ramp Network", "Mercuryo", "Simplex", "Bitrefill", "PayKassa.pro", "Oobit", "Finrax", "Coinify",
}
CUSTODIANS = {
    "Copper", "BitGo", "Cobo", "Anchorage Digital", "Ceffu", "Prime Trust", "Zero Hash", "Paxos",
    "Coinbase Prime", "Matrixport", "Bitcoin Suisse",
}
OTHER = {
    "Stake.com", "1xBet", "Roobet", "Rollbit", "Duelbits", "BetFury", "Gamdom", "Bitcasino", "TigerGaming",
    "Arkham", "Celsius Network", "BlockFi", "Nexo", "Voyager", "Abra", "YouHodler", "SwissBorg",
}

# Names the Tron seed already uses, so one company has one name on both chains.
RENAME = {
    "Woo Network": "WOO X", "HashKey Exchange": "HashKey", "Klever": "Klever Exchange",
    "FastEx": "Fastex", "Probit": "ProBit", "Hoo": "Hoo.com",
}

CIRCLE_V2 = "developers.circle.com/cctp/references/contract-addresses"
CIRCLE_V1 = "developers.circle.com/cctp/v1/evm-smart-contracts"
TETHER = "Tether treasury wallet; github.com/tetherto/pub treasury_wallets.txt"
LLAMA = "github.com/DefiLlama/DefiLlama-Adapters "
UNI_V3 = "Pool address computed from the Uniswap V3 factory (CREATE2)"

# address, entity_name, entity_type, region, label_source, confidence
ANCHORS = [
    # Spellbook has this one as Luno, but every VALR deposit address pays into it
    ("0x05cdb1526f6e224e02919a4c018d9784ea25eb3d", "VALR", "exchange", "african", "Arkham VALR outflows match this wallet; Spellbook lists it as Luno", "high"),
    ("0x7ce3ec6845780e8f69b1a19edf8148d7cbb77a7d", "VALR", "exchange", "african", "Inferred: moves money both ways with the main VALR wallet; Arkham leaves these transfers out of VALR flows", "medium"),
    ("0x0000000000000000000000000000000000000000", "Null address", "mint_burn", "n/a", "Ethereum zero address", "high"),
    ("0xdac17f958d2ee523a2206206994597c13d831ec7", "Tether", "issuer", "global", "USDT token contract", "high"),
    ("0xc6cde7c39eb2f0f0095f41570af89efc2c1ea828", "Tether", "issuer", "global", TETHER, "high"),
    ("0xb4be45fdbed00e9c82a005fa930c3529902e7d2e", "Tether", "issuer", "global", TETHER, "high"),
    ("0x5754284f345afc66a98fbb0a0afe71e0f007b949", "Tether", "issuer", "global", TETHER, "high"),
    ("0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48", "Circle", "issuer", "global", "USDC token contract", "high"),
    ("0xbd3fa81b58ba92a82136038b25adec7066af3155", "Circle CCTP", "bridge", "global", "TokenMessenger V1; " + CIRCLE_V1, "high"),
    ("0x0a992d191deec32afe36203ad87d7d289a738f81", "Circle CCTP", "bridge", "global", "MessageTransmitter V1; " + CIRCLE_V1, "high"),
    ("0xc4922d64a24675e16e1586e3e3aa56c06fabe907", "Circle CCTP", "bridge", "global", "TokenMinter V1; " + CIRCLE_V1, "high"),
    ("0x28b5a0e9c621a5badaa536219b3a228c8168cf5d", "Circle CCTP", "bridge", "global", "TokenMessenger V2; " + CIRCLE_V2, "high"),
    ("0x81d40f21f12a8f0e3252bccb954d722d4c464b64", "Circle CCTP", "bridge", "global", "MessageTransmitter V2; " + CIRCLE_V2, "high"),
    ("0xfd78ee919681417d192449715b2594ab58f5d002", "Circle CCTP", "bridge", "global", "TokenMinter V2; " + CIRCLE_V2, "high"),
    ("0xc026395860db2d07ee33e05fe50ed7bd583189c7", "Stargate", "bridge", "global", "V2 USDC pool; " + LLAMA + "projects/stargatefinance-v2", "medium"),
    ("0x933597a323eb81cae705c5bc29985172fd5a3973", "Stargate", "bridge", "global", "V2 USDT pool; " + LLAMA + "projects/stargatefinance-v2", "medium"),
    ("0xc186fa914353c44b2e33ebe05f21846f1048beda", "Across", "bridge", "global", "Hub pool; " + LLAMA + "projects/across", "medium"),
    ("0x16c9c78dbb224889e3e2adef991c8c4438ea797b", "Paycrest", "payment_provider", "african", "Paycrest Gateway contract; Paycrest GitHub README", "high"),
    ("0x000000000004444c5dc75cb358380d2e3de08a90", "Uniswap V4", "dex_pool", "global", "PoolManager; " + LLAMA + "projects/uniswap-v4", "medium"),
    ("0xbebc44782c7db0a1a60cb6fe97d0b483032ff1c7", "Curve", "dex_pool", "global", "3pool; " + LLAMA + "projects/curve", "medium"),
    ("0xbbbbbbbbbb9cc5e90e3b3af64bdaf62c37eeffcb", "Morpho", "defi", "global", "Morpho Blue; " + LLAMA + "projects/mezzanine", "medium"),
    ("0x3416cf6c708da44db2624d63ea0aaef7113527c6", "Uniswap V3", "dex_pool", "global", "USDC/USDT 0.01% pool; " + UNI_V3, "medium"),
    ("0x7858e59e0c01ea06df3af3d20ac7b0003275d4bf", "Uniswap V3", "dex_pool", "global", "USDC/USDT 0.05% pool; " + UNI_V3, "medium"),
    ("0xe0554a476a092703abdb3ef35c80e0d76d32939f", "Uniswap V3", "dex_pool", "global", "USDC/WETH 0.01% pool; " + UNI_V3, "medium"),
    ("0x88e6a0c2ddd26feeb64f039a2c41296fcb3f5640", "Uniswap V3", "dex_pool", "global", "USDC/WETH 0.05% pool; " + UNI_V3, "medium"),
    ("0x8ad599c3a0ff1de082011efddc58f1908eb6e6d8", "Uniswap V3", "dex_pool", "global", "USDC/WETH 0.3% pool; " + UNI_V3, "medium"),
    ("0xc7bbec68d12a0d1830360f8ec58fa599ba1b0e9b", "Uniswap V3", "dex_pool", "global", "USDT/WETH 0.01% pool; " + UNI_V3, "medium"),
    ("0x11b815efb8f581194ae79006d24e0d814b7697f6", "Uniswap V3", "dex_pool", "global", "USDT/WETH 0.05% pool; " + UNI_V3, "medium"),
    ("0x4e68ccd3e89f51c3074ca5072bbac773960dfa36", "Uniswap V3", "dex_pool", "global", "USDT/WETH 0.3% pool; " + UNI_V3, "medium"),
    ("0x99ac8ca7087fa4a2a1fb6357269965a2014abc35", "Uniswap V3", "dex_pool", "global", "WBTC/USDC 0.3% pool; " + UNI_V3, "medium"),
    ("0x9a772018fbd77fcd2d25657e5c547baff3fd7d16", "Uniswap V3", "dex_pool", "global", "WBTC/USDC 0.05% pool; " + UNI_V3, "medium"),
    ("0x9db9e0e53058c89e5b94e29621a205198648425b", "Uniswap V3", "dex_pool", "global", "WBTC/USDT 0.3% pool; " + UNI_V3, "medium"),
    ("0x56534741cd8b152df6d48adf7ac51f75169a83b2", "Uniswap V3", "dex_pool", "global", "WBTC/USDT 0.05% pool; " + UNI_V3, "medium"),
]


def fetch(url):
    with urllib.request.urlopen(url, timeout=60) as resp:
        return resp.read().decode("utf-8")


def entity_type(name):
    if name in PAYMENT_PROVIDERS:
        return "payment_provider"
    if name in CUSTODIANS:
        return "custodian"
    if name in OTHER:
        return "other"
    return "exchange"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default=DEFAULT_OUT)
    args = parser.parse_args()

    rows = {}
    for address, *rest in ANCHORS:
        rows[address.lower()] = [address.lower(), *rest]

    pattern = re.compile(r"\((0x[0-9a-fA-F]{40}),\s*'((?:[^']|'')+)',\s*'((?:[^']|'')+)'")
    found = 0
    for address, name, _ in pattern.findall(fetch(SPELLBOOK_URL)):
        found += 1
        name = name.replace("''", "'")
        region = "african" if name in AFRICAN else "foreign"
        kind = entity_type(name)
        name = RENAME.get(name, name)
        rows.setdefault(address.lower(), [
            address.lower(), name, kind, region, "Dune Spellbook cex_evms_addresses", "medium",
        ])
    if found < 1000:
        raise SystemExit(f"Only {found} rows read from Spellbook. The file format has probably changed; nothing written.")

    with open(args.out, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(["address", "entity_name", "entity_type", "region", "label_source", "confidence"])
        for row in sorted(rows.values(), key=lambda r: (r[3] != "african", r[1].lower(), r[0])):
            writer.writerow(row)
    print(f"{len(rows)} addresses written to {os.path.normpath(args.out)}")


if __name__ == "__main__":
    main()
