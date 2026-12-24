-- Top 20 earners in the seven countries, measured and estimated revenue together (question 5).
-- is_group = true is a group of unnamed earners, not one company.
with revenue as (

    select earner_name, earner_ownership, revenue_usd_low, revenue_usd_base, revenue_usd_high,
           revenue_usd_base as measured_base, 0 as estimated_base
    from {{ ref('fct_revenue_attribution') }}
    union all
    select earner_name, earner_ownership, revenue_usd_low, revenue_usd_base, revenue_usd_high,
           0 as measured_base, revenue_usd_base as estimated_base
    from {{ ref('fct_country_revenue_estimate') }}

),

earners as (

    select
        earner_name,
        earner_ownership,
        sum(revenue_usd_low)                            as low,
        sum(revenue_usd_base)                           as base,
        sum(revenue_usd_high)                           as high,
        sum(measured_base)                              as measured_base,
        sum(estimated_base)                             as estimated_base
    from revenue
    group by 1, 2

)

select
    row_number() over (order by base desc)              as rank,
    earner_name,
    earner_ownership,
    contains_substr(earner_name, '(estimate)')
        or contains_substr(earner_name, 'order book')
        or contains_substr(earner_name, 'order-book')
        or contains_substr(earner_name, 'not attributed')
        or earner_name = 'Circle distributors'          as is_group,
    round(low)                                          as revenue_low,
    round(base)                                         as revenue_base,
    round(high)                                         as revenue_high,
    round(safe_divide(base, sum(base) over ()), 3)      as share_of_total_base,
    round(measured_base)                                as measured_base,
    round(estimated_base)                               as estimated_base
from earners
qualify rank <= 20
order by rank
