{{ config(materialized='table') }}

/*
  FX layer: the premium buyers pay for USDT/USDC in local currency over the reference rate.
  One row = one exchange x stablecoin/fiat pair x day.

  premium = exchange closing price / reference rate - 1. Daily closes and the reference rate
  are taken at different times, so single days are noisy; the revenue uses the median premium
  for the pair over the window, and negative medians count as zero.

  Who earns it: whoever sells the stablecoin on the order book (market makers, OTC desks,
  arbitrage traders). Their names are not public, so the premium is split by a proxy: the
  share of the exchange's outside stablecoin flow (in and out, own wallets left out) that
  went to or came from foreign firms in fct_counterparty_flows. Sellers who bring USDT in
  from Bybit, Bitfinex or Binance to sell it for rand show up there. That share is counted
  as earned by offshore liquidity providers (Foreign); the rest stays Unknown, since the
  unlabelled flow can be local desks or customers. Exchanges with no counterparty data keep
  the whole premium as Unknown. One row per day, pair and earner group.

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
	  and volume_usd > 0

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

),

premium as (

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

),

foreign_share as (

    select
        entity_slug,
        safe_divide(
            sum(if(counterparty_region = 'foreign', usd, 0)),
            sum(if(counterparty_region in ('foreign', 'african', 'unlabelled'), usd, 0))
        )                                                   as foreign_flow_share
    from {{ ref('fct_counterparty_flows') }}
    group by 1

),

split as (

    select
        p.*,
        coalesce(f.foreign_flow_share, 0)                   as foreign_flow_share
    from premium as p
    left join foreign_share as f
        on f.entity_slug = p.exchange_slug

)

-- offshore liquidity providers
select
    activity_date, exchange_slug, exchange_name, exchange_ownership, pair, stablecoin, fiat,
    volume_usd, close_price, reference_rate, daily_premium, median_premium,
    concat('Offshore liquidity providers (', coalesce(exchange_name, exchange_slug), ' order book)')
                                                            as earner_name,
    'Foreign'                                               as earner_ownership,
    value_chain_layer,
    revenue_line,
    foreign_flow_share                                      as earner_share,
    'counterparty_foreign_flow_share'                       as earner_share_basis,
    revenue_usd_low  * foreign_flow_share                   as revenue_usd_low,
    revenue_usd_base * foreign_flow_share                   as revenue_usd_base,
    revenue_usd_high * foreign_flow_share                   as revenue_usd_high,
    confidence_rating,
    assumption_version
from split
where foreign_flow_share > 0

union all

-- the rest: local desks, customers or unlabelled sellers
select
    activity_date, exchange_slug, exchange_name, exchange_ownership, pair, stablecoin, fiat,
    volume_usd, close_price, reference_rate, daily_premium, median_premium,
    earner_name,
    earner_ownership,
    value_chain_layer,
    revenue_line,
    1 - foreign_flow_share                                  as earner_share,
    if(foreign_flow_share > 0, 'counterparty_remaining_share', 'no_counterparty_data')
                                                            as earner_share_basis,
    revenue_usd_low  * (1 - foreign_flow_share)             as revenue_usd_low,
    revenue_usd_base * (1 - foreign_flow_share)             as revenue_usd_base,
    revenue_usd_high * (1 - foreign_flow_share)             as revenue_usd_high,
    confidence_rating,
    assumption_version
from split
where foreign_flow_share < 1
