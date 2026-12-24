-- Revenue map for the study window: each layer and ownership group across the seven countries.
-- revenue_low / base / high = measured companies + country estimates.
-- measured_base is the revenue at the companies we have data for (fct_revenue_attribution);
-- estimated_base is the rest of each country's inflow (fct_country_revenue_estimate).
with revenue as (

    select
        value_chain_layer, earner_ownership,
        revenue_usd_low, revenue_usd_base, revenue_usd_high,
        revenue_usd_base                                    as measured_base,
        0                                                   as estimated_base
    from {{ ref('fct_revenue_attribution') }}

    union all

    select
        value_chain_layer, earner_ownership,
        revenue_usd_low, revenue_usd_base, revenue_usd_high,
        0                                                   as measured_base,
        revenue_usd_base                                    as estimated_base
    from {{ ref('fct_country_revenue_estimate') }}

),

grouped as (

    select
        value_chain_layer,
        earner_ownership,
        sum(revenue_usd_low)                                as low,
        sum(revenue_usd_base)                               as base,
        sum(revenue_usd_high)                               as high,
        sum(measured_base)                                  as measured_base,
        sum(estimated_base)                                 as estimated_base
    from revenue
    group by 1, 2

),

inflow as (

    select sum(stablecoin_inflow_usd_base) as inflow_usd
    from {{ ref('fct_country_stablecoin_estimate') }}

)

select
    g.value_chain_layer,
    g.earner_ownership,
    round(g.low)                                            as revenue_low,
    round(g.base)                                           as revenue_base,
    round(g.high)                                           as revenue_high,
    round(safe_divide(g.base, sum(g.base) over ()), 3)      as share_of_total_base,
    round(g.measured_base)                                  as measured_base,
    round(g.estimated_base)                                 as estimated_base,
    round(safe_divide(g.base, i.inflow_usd) * 100, 4)       as base_per_100_usd_received
from grouped as g
cross join inflow as i
order by g.base desc
