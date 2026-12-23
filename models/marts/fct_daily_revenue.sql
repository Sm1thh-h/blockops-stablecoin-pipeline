{{ config(materialized='table') }}

/*
  One row = one entity x chain x stablecoin x pair x day x revenue line.

  Revenue lines (exchange layer only):
    withdrawal_fee  outflow_count x flat withdrawal fee. Observable base, but an upper bound
                    (outflows include sweeps and transfers to other exchanges).
    trading_fee     order-book volume on stablecoin pairs x (maker fee + taker fee).
                    Volume comes from the exchange APIs (stg_exchange__daily_volume). Exchanges
                    with no API data use a monthly estimate from the exchange_volume_estimates seed.
                    Order-book trades happen off-chain, so chain is 'not_applicable'.

  Rates come from the revenue_assumptions seed. Low/base/high come from rate_low,
  rate_value and rate_high. rate_value is the headline tier, so the base case sits near
  the top of what large traders pay.

  Run:
    dbt build -s +fct_daily_revenue
*/

with daily as (

    select * from {{ ref('int_arkham_entity_stablecoin_daily') }}

),

registry as (

    select
        entity_slug,
        entity_name,
        ownership_classification,
        headquarters
    from {{ ref('entity_registry') }}

),

assumptions as (

    select
        entity_slug,
        fee_market                      as rate_fee_market,
        fee_type,
        nullif(nullif(trim(chain), ''), 'all') as rate_chain,
        stablecoin,
        rate_value,
        rate_low,
        rate_high,
        confidence                      as rate_confidence,
        status                          as rate_status,
        source_url                      as rate_source_url
    from {{ ref('revenue_assumptions') }}

),

-- 1. Withdrawal fees. Prefer a chain-specific rate, fall back to a rate with no chain.
withdrawal_matched as (

    select
        d.entity_slug,
        d.chain,
        d.stablecoin,
        d.activity_date,
        d.outflow_count                 as volume_base,
        'withdrawal_count'              as volume_base_unit,
        a.rate_fee_market,
        a.rate_value,
        a.rate_low,
        a.rate_high,
        a.rate_confidence,
        a.rate_status,
        a.rate_source_url,
        row_number() over (
            partition by d.entity_slug, d.chain, d.stablecoin, d.activity_date
            order by if(a.rate_chain = d.chain, 0, 1)
        )                               as match_rank
    from daily as d
    inner join assumptions as a
        on  a.entity_slug = d.entity_slug
        and a.stablecoin  = d.stablecoin
        and a.fee_type    = 'stablecoin_withdrawal_fee'
        and (a.rate_chain = d.chain or a.rate_chain is null)

),

withdrawal_lines as (

    select
        entity_slug, chain, stablecoin,
        'not_applicable'                                    as pair,
        activity_date,
        'withdrawal_fee'                                    as revenue_line,
        volume_base, volume_base_unit,
        rate_fee_market, rate_confidence, rate_status, rate_source_url,
        'USD per withdrawal'                                as rate_unit,
        coalesce(rate_low, rate_value)                      as rate_low,
        rate_value                                          as rate_base,
        coalesce(rate_high, rate_value)                     as rate_high,
        volume_base * coalesce(rate_low, rate_value)        as revenue_usd_low,
        volume_base * rate_value                            as revenue_usd_base,
        volume_base * coalesce(rate_high, rate_value)       as revenue_usd_high,
        'raw_onchain_labelled_only'                         as volume_status
    from withdrawal_matched
    where match_rank = 1

),

-- 2. Trading fees on the exchange order books.
--    Every trade has a maker and a taker and the exchange charges both, so the
--    rate per dollar traded is maker fee + taker fee. A missing maker row counts as 0
--    (VALR USDT/USDC has a taker fee only; maker is 0%).
--    Percent values in the seed are percentages, so 0.1 means 0.1%.
trading_rates as (

    select
        entity_slug,
        stablecoin,
        string_agg(distinct rate_fee_market)                        as rate_fee_market,
        sum(coalesce(rate_low, rate_value))  / 100                  as rate_low,
        sum(rate_value)                      / 100                  as rate_base,
        sum(coalesce(rate_high, rate_value)) / 100                  as rate_high,
        if(countif(rate_confidence = 'Low') > 0, 'Low', 'Medium')   as rate_confidence,
        string_agg(distinct rate_status)                            as rate_status,
        string_agg(distinct rate_source_url)                        as rate_source_url
    from assumptions
    where fee_type in ('trading_fee_maker', 'trading_fee_taker', 'trading_fee_taker_stable_to_stable')
    group by entity_slug, stablecoin

),

measured_volume as (

    select
        entity_slug,
        stablecoin,
        stablecoin                                          as rate_stablecoin,
        pair,
        activity_date,
        volume_usd                                          as volume_low,
        volume_usd                                          as volume_base,
        volume_usd                                          as volume_high,
        'order_book_measured'                               as volume_status
    from {{ ref('stg_exchange__daily_volume') }}

),

-- Monthly estimates spread evenly over their days. Skipped for any exchange that
-- has measured volume above zero, so the same volume is never counted twice. Pairs that
-- only return zero rows (Quidax in November) do not count as measured.
estimated_volume as (

    select
        e.entity_slug,
        e.stablecoin,
        e.rate_stablecoin,
        e.pair,
        day                                                 as activity_date,
        e.volume_usd_low  / (date_diff(e.period_end, e.period_start, day) + 1) as volume_low,
        e.volume_usd_base / (date_diff(e.period_end, e.period_start, day) + 1) as volume_base,
        e.volume_usd_high / (date_diff(e.period_end, e.period_start, day) + 1) as volume_high,
        'estimate'                                          as volume_status
    from {{ ref('exchange_volume_estimates') }} as e,
        unnest(generate_date_array(e.period_start, e.period_end)) as day
    where day between '{{ var("study_start_date") }}' and '{{ var("study_end_date") }}'
      and e.entity_slug not in (select distinct entity_slug from measured_volume where volume_base > 0)

),

trading_volume as (

    select * from measured_volume
    union all
    select * from estimated_volume

),

trading_lines as (

    select
        v.entity_slug,
        'not_applicable'                                    as chain,
        v.stablecoin,
        v.pair,
        v.activity_date,
        'trading_fee'                                       as revenue_line,
        v.volume_base,
        'order_book_volume_usd'                             as volume_base_unit,
        t.rate_fee_market, t.rate_confidence, t.rate_status, t.rate_source_url,
        'fraction of traded value (maker + taker)'          as rate_unit,
        t.rate_low, t.rate_base, t.rate_high,
        v.volume_low  * t.rate_low                          as revenue_usd_low,
        v.volume_base * t.rate_base                         as revenue_usd_base,
        v.volume_high * t.rate_high                         as revenue_usd_high,
        v.volume_status
    from trading_volume as v
    -- inner join: exchanges with no fee rows (e.g. Binance) drop out here;
    -- tests/assert_exchange_volume_has_fee_rate.sql warns when that happens to a registry entity
    inner join trading_rates as t
        on  t.entity_slug = v.entity_slug
        and t.stablecoin  = v.rate_stablecoin

),

all_lines as (

    select * from withdrawal_lines
    union all
    select * from trading_lines

)

select
    l.entity_slug,
    r.entity_name,
    r.ownership_classification,
    r.headquarters,
    l.chain,
    l.stablecoin,
    l.pair,
    l.activity_date,
    l.revenue_line,
    l.volume_base,
    l.volume_base_unit,
    l.rate_unit,
    l.rate_low,
    l.rate_base,
    l.rate_high,
    l.revenue_usd_low,
    l.revenue_usd_base,
    l.revenue_usd_high,
    l.rate_fee_market,
    l.rate_status,
    l.rate_source_url,
    -- Never above Medium. Low when the rate is Low or the volume is an estimate.
    if(l.rate_confidence = 'Low' or l.volume_status = 'estimate', 'Low', 'Medium')
                                                            as confidence_rating,
    l.volume_status,
    '{{ var("assumption_version", "v1") }}'                 as assumption_version
from all_lines as l
left join registry as r
    using (entity_slug)
