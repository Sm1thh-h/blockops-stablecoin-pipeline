{{ config(materialized='table') }}

/*
  One row = one entity x chain x stablecoin x day x revenue line.

  Revenue lines (exchange layer only):
    withdrawal_fee  outflow_count x flat withdrawal fee. Observable base, but an upper bound
                    (outflows include sweeps and transfers to other exchanges).
    trading_proxy   external_volume_usd x assumed traded share x trading fee rate. The chain
                    data does not show trades, so this is a scenario line, not a measurement.

  Rates come from the revenue_assumptions seed. Low/base/high come from rate_low,
  rate_value and rate_high. A NULL base means the seed has no headline figure.

  Set the traded-share assumptions per run, for example:
    dbt run -s mart_exchange_layer_revenue_daily --vars '{trading_share_base: 0.3}'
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
        entity_slug, chain, stablecoin, activity_date,
        'withdrawal_fee'                                    as revenue_line,
        volume_base, volume_base_unit,
        rate_fee_market, rate_confidence, rate_status, rate_source_url,
        'USD per withdrawal'                                as rate_unit,
        coalesce(rate_low, rate_value)                      as rate_low,
        rate_value                                          as rate_base,
        coalesce(rate_high, rate_value)                     as rate_high,
        volume_base * coalesce(rate_low, rate_value)        as revenue_usd_low,
        volume_base * rate_value                            as revenue_usd_base,
        volume_base * coalesce(rate_high, rate_value)       as revenue_usd_high
    from withdrawal_matched
    where match_rank = 1

),

-- 2. Trading fees, collapsed to one low / base / high rate per entity and stablecoin.
--    Percent values in the seed are percentages, so 0.1 means 0.1%.
trading_rates as (

    select
        entity_slug,
        stablecoin,
        string_agg(distinct rate_fee_market)                    as rate_fee_market,
        min(coalesce(rate_low, rate_value))  / 100              as rate_low,
        avg(rate_value)                      / 100              as rate_base,
        max(coalesce(rate_high, rate_value)) / 100              as rate_high,
        if(countif(rate_confidence = 'Low') > 0, 'Low', 'Medium') as rate_confidence,
        string_agg(distinct rate_status)                        as rate_status,
        string_agg(distinct rate_source_url)                    as rate_source_url
    from assumptions
    where fee_type in ('trading_fee_maker', 'trading_fee_taker')
    group by entity_slug, stablecoin

),

trading_lines as (

    select
        d.entity_slug, d.chain, d.stablecoin, d.activity_date,
        'trading_proxy'                                     as revenue_line,
        d.external_volume_usd                               as volume_base,
        'external_volume_usd'                               as volume_base_unit,
        t.rate_fee_market, t.rate_confidence, t.rate_status, t.rate_source_url,
        'fraction of traded value'                          as rate_unit,
        t.rate_low, t.rate_base, t.rate_high,
        d.external_volume_usd * {{ var('trading_share_low', 0) }}
            * t.rate_low                                    as revenue_usd_low,
        d.external_volume_usd * {{ var('trading_share_base', 'cast(null as float64)') }}
            * t.rate_base                                   as revenue_usd_base,
        d.external_volume_usd * {{ var('trading_share_high', 1) }}
            * t.rate_high                                   as revenue_usd_high
    from daily as d
    inner join trading_rates as t
        on  t.entity_slug = d.entity_slug
        and t.stablecoin  = d.stablecoin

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
    -- Volume data is low-medium at best, so the overall rating never exceeds Medium.
    if(l.rate_confidence = 'Low' or l.revenue_line = 'trading_proxy', 'Low', 'Medium')
                                                            as confidence_rating,
    'raw_onchain_labelled_only'                             as volume_status,
    '{{ var("assumption_version", "v1") }}'                 as assumption_version
from all_lines as l
left join registry as r
    using (entity_slug)
