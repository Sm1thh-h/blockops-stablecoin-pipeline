# Exchange trading volume pull

`pull_exchange_trading_volume.py` pulls daily USDT/USDC trading volume from exchange
market-data APIs for the study window. Stdlib only, apart from the optional BigQuery load.

## Where to put it

Copy it to `ingestion/exchange market data/` in the dbt repo. It reads the window from
`dbt_project.yml` (`study_start_date`, `study_end_date`), the same as the dbt models
and the Arkham pull, so changing the window there changes it here too.

## Run (Mac)

```bash
cd "ingestion/exchange market data"
python3 pull_exchange_trading_volume.py                 # all sources, loads to BigQuery
python3 pull_exchange_trading_volume.py --no-load       # CSV only, no BigQuery
python3 pull_exchange_trading_volume.py --sources valr,binance --start 2026-10-01 --end 2026-10-31
```

Optional keys, as environment variables:

- `LUNO_API_KEY_ID`, `LUNO_API_KEY_SECRET`: Luno candles need a key (read-only is enough).
  Without them Luno is skipped.
- `COINGECKO_API_KEY`: demo key. Works without one, at a lower rate limit.

If you get `CERTIFICATE_VERIFY_FAILED`, run `/Applications/Python 3.x/Install Certificates.command`
once, or `pip install certifi`.

A CSV copy also goes to `./out`:

- `exchange_daily_volume_<start>_<end>.csv`: one row per exchange x pair x day
- `pull_log_<start>_<end>.txt`: pairs found and days covered
- `quidax_recent_daily_volume_<date>.csv`: Quidax days outside the window (see below)

By default the run appends to `blockops-stablecoin-africa.raw_exchange_market.exchange_daily_volume`.
It appends, so dedupe on the latest `pulled_at` in staging.

## What each source gives for 1-30 Nov 2026 (tested 20 Dec 2026)

| Source | Key | Nov 2026 | Pairs | Notes |
|---|---|---|---|---|
| VALR buckets | none | yes, 30/30 days | USDTZAR, USDCZAR, USDTUSDC, USDCKES (USDTKES: no trades) | Daily base and quote volume. Max 300 buckets a call. |
| Binance klines | none | yes, 30/30 days | USDTZAR | USDTNGN is suspended (status BREAK), no Nov data. No KES, GHS, UGX, TZS or EGP spot pairs. |
| CoinGecko volume_chart | optional | yes, 30/30 days | whole exchange, all pairs | binance, valr, luno, yellow (Yellow PRO). BTC converted at daily BTC/USD. Cross-check only; day alignment is +/- 1 day. |
| Luno candles | needed | should work, not tested | USDT and USDC vs NGN, ZAR, ZARU, KES; USDCUSDT | Public endpoints are last 24h only. Candles go back further with a key. |
| Quidax k-line | none | no | USDT/USDC vs NGN, cNGN, GHS, KES, ZAR, USD | Serves only the latest 300 hourly candles (about 12 days). Nov is gone. |
| Busha | - | no | - | No public market-data API. |
| Yellow Card | - | no | - | B2B API only, needs an account. |

Sample run, Nov 2026 totals (`sample_output/`):

- VALR USDT/ZAR 401.6m USD, USDC/ZAR 15.6m, USDT/USDC 16.9m
- Binance USDT/ZAR 25.0m
- CoinGecko whole-exchange: VALR 486.7m, Luno 239.1m, Yellow PRO 195.4m, Binance 227.8bn
- Quidax, 8-19 Dec: USDT/NGN about 1.6m a day, USDC/NGN about 94k a day

## Gaps

- Quidax Nov: not recoverable from the public API. Options: use the Dec run-rate as a
  proxy for Nov, or ask Quidax. Running this script daily from now on would build history.
- Nigeria is thin overall. Binance NGN spot is suspended, and most NGN volume is P2P
  (Binance, Bybit), which has no public history.
- Luno without any key: rough estimate only. CoinGecko puts Luno at 239.1m USD for all of
  Nov. On 21 Dec its USDT/USDC vs fiat pairs were about 8% of Luno's volume (USDT/ZAR 565k,
  USDC/ZAR 138k, USDT/NGN 120k a day; CoinGecko counts the ZARU books twice, so ignore those).
  8% x 239.1m gives about 19m USD for Nov, low confidence.
- Busha and Yellow Card: no trading data. Only the on-chain proxy covers them.
- KES, GHS, UGX, TZS, EGP: almost nothing on order books (VALR USDC/KES traded zero in Nov).
- Volume is not revenue. Multiply by the take-rate sheet's maker/taker rates; the spread
  needs a reference FX rate as a separate step.

## On-chain proxy (in the repo, not changed here)

`fct_daily_revenue.sql` builds `trading_proxy` as
`external_volume_usd x trading_share x trading fee`, and `trading_share_base` defaults to NULL,
so the base case is empty. How to improve it:

1. For VALR (and Luno once keyed), replace the proxy with measured volume from this pull
   x the fee rate. That makes it a measured line.
2. Calibrate the share: for VALR in Nov, exchange volume / on-chain stablecoin inflows to
   VALR's labelled wallets gives a real turnover ratio. Use that ratio (or a low/high around
   it) for Busha and Yellow Card, which only have on-chain data.
3. Use the Tron labels (`entity-registry/tron_address_labels.csv`) with
   `stg_tron__stablecoin_transfers` for the inflows. Only VALR has Tron wallets in the seed,
   so Luno, Quidax, Busha and Yellow Card wallets are still the main gap.

# FX reference rates (for spreads)

`pull_fx_reference_rates.py` pulls one USD reference rate a day for NGN, ZAR, KES, GHS,
UGX, TZS and EGP (plus USDT and USDC, to check the 1 USD assumption). Same window config,
same defaults: loads to `raw_exchange_market.fx_reference_daily` and keeps a CSV in `./out`.

```bash
python3 pull_fx_reference_rates.py              # loads to BigQuery
python3 pull_fx_reference_rates.py --no-load    # CSV only
```

Source: fawazahmed0/currency-api, a free daily snapshot of mid-market rates published as an
npm package (one version per day). No key. Read from jsDelivr, falling back to the npm
registry. It is an aggregator, not a central bank rate, and the snapshot time in the day
is not fixed, so use medians or monthly averages, not single days.

Sample, Nov 2026 (`sample_output/`): all 30 days present. USDT traded at 0.9999 to 1.0025 USD.

Premium of the exchange close price over the reference rate, Nov 2026, median (range):

- VALR USDT/ZAR 0.53% (-0.13% to 2.26%)
- VALR USDC/ZAR 0.66% (-0.07% to 2.35%)
- Binance USDT/ZAR 0.56% (-0.22% to 2.33%)

Spread revenue = premium x volume is an upper bound: the premium also pays for the
market maker's FX cost and risk, and on an order book most of it goes to market makers,
not the exchange. Treat it as the value captured by the trading layer as a whole, and keep
the exchange's own take to the fee line.

Example query:

```sql
with px as (
  select exchange, pair, stablecoin, fiat, activity_date,
         safe_cast(close_price as float64) as close_price, volume_usd
  from `blockops-stablecoin-africa.raw_exchange_market.exchange_daily_volume`
  where source = 'exchange_api' and pair_type = 'stable_to_fiat'
  qualify row_number() over (partition by exchange, pair, activity_date order by pulled_at desc) = 1
),
fx as (
  select rate_date, currency, units_per_usd
  from `blockops-stablecoin-africa.raw_exchange_market.fx_reference_daily`
  qualify row_number() over (partition by rate_date, currency order by pulled_at desc) = 1
)
select px.exchange, px.pair,
       sum(px.volume_usd)                                             as volume_usd,
       approx_quantiles(px.close_price / fx.units_per_usd - 1, 2)[offset(1)] as median_premium,
       sum(px.volume_usd * (px.close_price / fx.units_per_usd - 1))   as premium_value_usd
from px
join fx on fx.rate_date = px.activity_date and fx.currency = px.fiat
group by 1, 2
order by volume_usd desc
```
