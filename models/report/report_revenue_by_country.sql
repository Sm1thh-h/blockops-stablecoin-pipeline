-- Revenue by country for the study window, split into measured and estimated, and by who earns it.
-- Measured revenue goes to the main country of the company whose activity produced it.
with revenue as (

    select
        -- the only Binance pair in the data is USDT/ZAR, and Binance is not in entity_registry
        coalesce(r.primary_operating_country,
                 if(a.flow_entity_slug = 'binance', 'South Africa', 'Not assigned'))
                                                            as country,
        a.earner_ownership,
        a.revenue_usd_low, a.revenue_usd_base, a.revenue_usd_high,
        a.revenue_usd_base                                  as measured_base,
        0                                                   as estimated_base
    from {{ ref('fct_revenue_attribution') }} as a
    left join {{ ref('entity_registry') }} as r
        on r.entity_slug = a.flow_entity_slug

    union all

    select
        country,
        earner_ownership,
        revenue_usd_low, revenue_usd_base, revenue_usd_high,
        0                                                   as measured_base,
        revenue_usd_base                                    as estimated_base
    from {{ ref('fct_country_revenue_estimate') }}

),

by_country as (

    select
        country,
        sum(revenue_usd_low)                                as low,
        sum(revenue_usd_base)                               as base,
        sum(revenue_usd_high)                               as high,
        sum(measured_base)                                  as measured_base,
        sum(estimated_base)                                 as estimated_base,
        sum(if(earner_ownership = 'African', revenue_usd_base, 0))       as african_base,
        sum(if(earner_ownership = 'Foreign', revenue_usd_base, 0))       as foreign_base,
        sum(if(earner_ownership = 'Decentralised', revenue_usd_base, 0)) as network_base,
        sum(if(earner_ownership = 'Local P2P traders', revenue_usd_base, 0)) as local_trader_base,
        sum(if(earner_ownership = 'Unknown', revenue_usd_base, 0))       as unknown_base
    from revenue
    group by 1

)

select
    b.country,
    round(b.low)                                            as revenue_low,
    round(b.base)                                           as revenue_base,
    round(b.high)                                           as revenue_high,
    round(safe_divide(b.base, sum(b.base) over ()), 3)      as share_of_total_base,
    round(b.measured_base)                                  as measured_base,
    round(b.estimated_base)                                 as estimated_base,
    round(b.african_base)                                   as african_base,
    round(b.foreign_base)                                   as foreign_base,
    round(b.network_base)                                   as network_base,
    round(b.local_trader_base)                              as local_trader_base,
    round(b.unknown_base)                                   as unknown_base,
    round(c.stablecoin_inflow_usd_base)                     as inflow_base_usd,
    round(safe_divide(b.base, c.stablecoin_inflow_usd_base) * 100, 4)
                                                            as base_per_100_usd_received,
    c.confidence_rating                                     as inflow_confidence
from by_country as b
left join {{ ref('fct_country_stablecoin_estimate') }} as c
    on c.country = b.country
order by revenue_base desc
