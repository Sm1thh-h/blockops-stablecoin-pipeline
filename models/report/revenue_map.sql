-- Revenue map for the study window: each layer and ownership group, with its share of the
-- total and the amount per $100 of on-chain stablecoin flow at the registry entities.
-- The per-$100 figure divides by adjusted on-chain volume, while exchange and FX lines come
-- from order-book volume, so read it as a rough scale, not an exact fee rate.
with revenue as (
    select
        value_chain_layer,
        earner_ownership,
        sum(revenue_usd_low)    as low,
        sum(revenue_usd_base)   as base,
        sum(revenue_usd_high)   as high
    from {{ ref('fct_revenue_attribution') }}
    group by 1, 2
),

flow as (
    select sum(adjusted_volume_usd) as onchain_volume_usd
    from {{ ref('fct_entity_stablecoin_daily') }}
)

select
    r.value_chain_layer,
    r.earner_ownership,
    round(r.low)                                            as revenue_low,
    round(r.base)                                           as revenue_base,
    round(r.high)                                           as revenue_high,
    round(safe_divide(r.base, sum(r.base) over ()), 3)      as share_of_total_base,
    round(safe_divide(r.base, f.onchain_volume_usd) * 100, 4) as base_per_100_usd_flow
from revenue as r
cross join flow as f
order by r.base desc
