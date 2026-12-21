{{ config(materialized='table') }}

/*
  FX layer: the premium buyers pay for USDT/USDC in local currency over the reference rate.
  One row = one exchange x stablecoin/fiat pair x day.

  premium = exchange closing price / reference rate - 1. Daily closes and the reference rate
  are taken at different times, so single days are noisy; the revenue uses the median premium
  for the pair over the window, and negative medians count as zero.

  Who earns it is not known: it goes to whoever sells the stablecoin on the order book
  (market makers, OTC desks, arbitrage traders), so earner_ownership is Unknown.

  Low / base / high:
    low   0
    base  volume x median premium x 0.5. The reference is a mid-market rate and part of the
          premium covers real costs of bringing dollars in (bank fees, exchange controls), so
          only half is treated as income. Same halving as take-rate sheet Q1.
    high  volume x median premium (all of it is income)
  Exchange trading fees are in fct_daily_revenue and are not repeated here.
*/

with volume as (

    select *
    from {{ ref('stg_exchange__daily_volume') }}
    where pair_type = 'stable_to_fiat'
      and close_price > 0

),

fx as (

    select rate_date, currency, units_per_usd
    from {{ ref('stg_fx__reference_daily') }}

),

daily as (

    select
        v.entity_slug,
        v.pair,
        v.stablecoin,
        v.fiat,
        v.activity_date,
        v.volume_usd,
        v.close_price,
        fx.units_per_usd                                    as reference_rate,
        safe_divide(v.close_price, fx.units_per_usd) - 1    as daily_premium
    from volume as v
    left join fx
        on  fx.currency  = v.fiat
        and fx.rate_date = v.activity_date

),

pair_median as (

    select
        entity_slug,
        pair,
        approx_quantiles(daily_premium, 100)[offset(50)]    as median_premium
    from daily
    where daily_premium is not null
    group by 1, 2

)

select
    d.activity_date,
    d.entity_slug                                           as exchange_slug,
    r.entity_name                                           as exchange_name,
    r.ownership_classification                              as exchange_ownership,
    d.pair,
    d.stablecoin,
    d.fiat,
    d.volume_usd,
    d.close_price,
    d.reference_rate,
    d.daily_premium,
    m.median_premium,
    concat(coalesce(r.entity_name, d.entity_slug), ' order-book sellers')
                                                            as earner_name,
    'Unknown'                                               as earner_ownership,
    'FX / off-ramp'                                         as value_chain_layer,
    'fx_premium_over_reference'                             as revenue_line,
    0.0                                                     as revenue_usd_low,
    d.volume_usd * greatest(m.median_premium, 0) * 0.5      as revenue_usd_base,
    d.volume_usd * greatest(m.median_premium, 0)            as revenue_usd_high,
    'Low'                                                   as confidence_rating,
    '{{ var("assumption_version", "v1") }}'                 as assumption_version
from daily as d
left join pair_median as m
    on  m.entity_slug = d.entity_slug
    and m.pair        = d.pair
left join {{ ref('entity_registry') }} as r
    on r.entity_slug = d.entity_slug
