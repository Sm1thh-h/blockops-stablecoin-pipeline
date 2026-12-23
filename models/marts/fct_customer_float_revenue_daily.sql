{{ config(materialized='table') }}

/*
  Issuer layer, second source: reserve income Tether and Circle earn on the stablecoins
  held in the outside tron wallets that registry exchanges pay out to
  (int_tron__customer_float_daily). Same yields and distributor split as
  fct_issuer_revenue_daily, from the issuer_yield_assumptions seed.

  One row = one issuer earner x exchange x stablecoin x day.

  Low halves the float, because some of these wallets may be other businesses passing the
  coins on rather than holding them. All rows are Low confidence.
*/

with float_daily as (

    select * from {{ ref('int_tron__customer_float_daily') }}

),

rates as (

    select
        stablecoin,
        any_value(issuer)                                               as issuer,
        max(if(metric = 'reserve_yield', rate_low, null))               as yield_low,
        max(if(metric = 'reserve_yield', rate_base, null))              as yield_base,
        max(if(metric = 'reserve_yield', rate_high, null))              as yield_high,
        max(if(metric = 'distributor_share', rate_base, null))          as share_base,
        max(if(metric = 'reserve_yield', earner_ownership, null))       as issuer_ownership,
        max(if(metric = 'distributor_share', earner_ownership, null))   as distributor_ownership
    from {{ ref('issuer_yield_assumptions') }}
    group by 1

),

income as (

    select
        f.activity_date,
        f.entity_slug,
        f.stablecoin,
        r.issuer,
        r.issuer_ownership,
        r.distributor_ownership,
        r.share_base,
        f.float_usd,
        f.float_usd * 0.5 * r.yield_low  / 365                          as income_low,
        f.float_usd       * r.yield_base / 365                          as income_base,
        f.float_usd       * r.yield_high / 365                          as income_high
    from float_daily as f
    inner join rates as r
        on r.stablecoin = f.stablecoin

)

select
    activity_date,
    'Stablecoin Issuer'                                     as value_chain_layer,
    'reserve_income_on_customer_float'                      as revenue_line,
    issuer                                                  as earner_name,
    issuer_ownership                                        as earner_ownership,
    entity_slug                                             as flow_entity_slug,
    'tron'                                                  as chain,
    stablecoin,
    float_usd,
    income_low  * (1 - share_base)                          as revenue_usd_low,
    income_base * (1 - share_base)                          as revenue_usd_base,
    income_high * (1 - share_base)                          as revenue_usd_high,
    'Low'                                                   as confidence_rating
from income

union all

select
    activity_date,
    'Stablecoin Issuer'                                     as value_chain_layer,
    'reserve_income_on_customer_float_paid_to_distributors' as revenue_line,
    concat(issuer, ' distributors')                         as earner_name,
    distributor_ownership                                   as earner_ownership,
    entity_slug                                             as flow_entity_slug,
    'tron'                                                  as chain,
    stablecoin,
    float_usd,
    income_low  * share_base                                as revenue_usd_low,
    income_base * share_base                                as revenue_usd_base,
    income_high * share_base                                as revenue_usd_high,
    'Low'                                                   as confidence_rating
from income
where share_base > 0
