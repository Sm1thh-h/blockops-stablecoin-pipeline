# blockops-stablecoin-pipeline

A dbt and BigQuery pipeline that follows USDT and USDC through African exchanges and payment companies, and estimates who earns money on the way. Built for BlockOps Network.

It answers three questions for a chosen study window:

1. How much stablecoin volume moves through African companies, and what kind of activity is it?
2. How much revenue does each layer of the value chain earn on it?
3. How much of that revenue stays with African companies?

The current study window is 1 to 30 November 2026.

## How it fits together

```
ingestion/ (Python)            BigQuery public data
Arkham, exchange APIs, FX      Ethereum, Tron
        |                             |
        +-------------+---------------+
                      |
            raw datasets in BigQuery
                      |
   models/staging         one cleaned model per source
                      |
   models/intermediate    labels, fees, transfers in one shape
                      |        + seeds/ (registries, fee assumptions)
   models/marts           fact tables and the revenue model
                      |
   models/report          the views to read
```

## Where to look first

| Question | View or table |
|---|---|
| Revenue by layer and ownership | `report_revenue_map` |
| Top 20 earners | `report_top_beneficiaries` |
| African against foreign companies | `report_africa_vs_foreign_companies` |
| Where the money goes when it leaves | `report_leakage_by_region`, `report_counterparty_owner` |
| What transfers are for | `report_use_case_split` |
| Raw against adjusted volume | `report_raw_vs_adjusted` |
| How complete the wallet labels are | `report_transfer_coverage` |
| Market dataset, per company, chain, coin and day | `fct_entity_stablecoin_daily` |
| Single transfers | `fct_stablecoin_transfers` |
| Revenue spread over single transfers | `fct_transfer_revenue_attribution` |
| Labelled wallets and their owners | `dim_entity_wallets` |

Every model and column is described in the `_*.yml` files. `dbt docs generate && dbt docs serve` shows them in the browser.

## Setup

You need Python 3.10 or newer and access to the `blockops-stablecoin-africa` BigQuery project.

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install dbt-bigquery google-cloud-bigquery requests pyyaml
gcloud auth application-default login
```

Add a `blockops_stablecoin_africa` profile to `~/.dbt/profiles.yml`:

```yaml
blockops_stablecoin_africa:
  target: dev
  outputs:
    dev:
      type: bigquery
      method: oauth
      project: blockops-stablecoin-africa
      dataset: dbt_dev
      location: US
      threads: 4
```

Then install the dbt packages with `dbt deps`.

API keys are read from environment variables and are never stored in the repo:

| Variable | Used by | Needed |
|---|---|---|
| `ARKHAM_API_KEY` | `ingestion/arkham_API/` | yes |
| `LUNO_API_KEY_ID`, `LUNO_API_KEY_SECRET` | exchange volume pull | no, Luno is skipped without them |
| `COINGECKO_API_KEY` | exchange volume pull | no, slower without it |

## Run

```bash
dbt seed --full-refresh
dbt run
dbt test
```

To rebuild one part, for example the transfer tables and everything after them:

```bash
dbt run --select fct_stablecoin_transfers+
```

### Cost

Tron alone has about 2.4 million USDT transfers a day, so a month is a large scan and `fct_stablecoin_transfers` is a large table. Three things keep the cost down:

- Read `fct_transfer_daily` or the report views, not the fact table.
- When you do query the fact table, filter on `block_date`.
- Set `transfer_scope: 'labelled'` in `dbt_project.yml` to keep only transfers with a known company on one side. The use-case split then no longer covers the whole market.

## Settings

All in `vars` in `dbt_project.yml`:

| Variable | Default | What it does |
|---|---|---|
| `study_start_date`, `study_end_date` | 2026-11-01, 2026-11-30 | The study window. Staging models and the ingestion scripts both read it. |
| `transfer_scope` | `all` | `all` or `labelled`, see Cost above. |
| `adjusted_min_transfer_usd` | 0.01 | Smaller transfers count as dust. |
| `adjusted_max_sender_transfers`, `adjusted_max_sender_volume_usd` | 1000, 10000000 | An unlabelled sender at or above both limits in the window is left out of adjusted volume as a bot or unknown service. |

### Changing the study window

1. Change the two dates in `dbt_project.yml`.
2. Rerun the ingestion scripts below, and extract Tron logs and fees for the new dates.
3. Update the seeds tied to a window: `token_price_daily`, `issuer_yield_assumptions` and `exchange_volume_estimates`.
4. For a window much longer or shorter than 30 days, scale the two `adjusted_max_sender_*` limits.
5. Run `dbt seed --full-refresh`, `dbt run` and `dbt test`. The tests fail if prices or yields do not match the new window.

## Data sources

| Source | What it gives | How it is loaded |
|---|---|---|
| BigQuery `crypto_ethereum` | Ethereum transfers and gas fees | read directly |
| BigQuery Tron dataset | Tron USDT/USDC logs and fees | extracted once into `raw_tron.stablecoin_logs` and `raw_tron.stablecoin_tx_fees` |
| Arkham | Company volumes, balances and counterparties | `ingestion/arkham_API/` |
| VALR, Binance, Quidax APIs | Order-book volume and prices | `ingestion/other_ingestion/pull_exchange_trading_volume.py` |
| Currency API | Reference exchange rates | `ingestion/other_ingestion/pull_fx_refrernce_rates.py` |
| CoinGecko | TRX and ETH prices | `seeds/token_price_daily.csv` |
| Dune Spellbook, DefiLlama, issuer pages | Wallet labels | `seeds/tron_address_labels.csv`, `seeds/evm_address_labels.csv` |
| Published fees and reports | Take rates and yields | assumption files in `seeds/` |

Refresh the Arkham data with:

```bash
cd ingestion/arkham_API
python pull_and_load_entity_transfer_raw.py      # daily volumes
python pull_and_load_entity_endpoints_raw.py     # balance snapshot
python pull_arkham_window_extras.py              # daily balances and counterparties
```

`build_evm_address_labels.py` in `ingestion/other_ingestion/` rebuilds the Ethereum label file.

## Method in short

- **Revenue** is volume, balance or count times a rate from the seeds, with a low, base and high case. Issuer income is the balance held times the reserve yield, not a fee per transfer.
- **Ownership** describes the company that earns the revenue. It is separate from where the company operates: Luno runs from South Africa and is foreign-owned.
- **Location** always comes from a known company, never from a wallet. An unlabelled wallet is `unattributed`, not "not African".
- **Transfer type is not purpose.** The use-case split puts P2P, business and unlabelled service transfers together under "Unlabelled wallets", because the chain does not tell them apart.
- **Adjusted volume** has two versions. `fct_entity_stablecoin_daily` only removes a company's internal moves. `is_adjusted_volume` in the transfer table also removes mints, bridges, dust, routing legs and bots. They are the project's own rules, not Visa's or Allium's.

## Known gaps

- On-chain data covers VALR and Luno. Quidax trading volume is an estimate from December 2026, and Busha and Yellow Card have no usable data, so results lean towards South Africa.
- Transfer-level data covers Tron and Ethereum. Solana, Base, Arbitrum and Avalanche are only in the Arkham totals.
- Tron network fees are an upper bound, because senders who stake or rent energy pay less.
- VALR's two main Ethereum wallets were identified by matching transfers against Arkham, because public label lists miss one and give the other to Luno. Check `report_transfer_coverage` before quoting transfer-level figures for a company.
- Arkham returns only the largest counterparties, so part of the outflow has no known destination.
- The wallet, infrastructure and compliance layers are assumptions with no on-chain evidence behind them.
- Company profiles are mostly unverified, and reported revenue is blank.
