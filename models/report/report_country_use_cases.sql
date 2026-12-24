-- What the stablecoins received are used for, per country and for all seven (brief: question 2).
with rows_all as (

    select country, use_case, usd_low, usd_base, usd_high
    from {{ ref('fct_country_use_case_estimate') }}

    union all

    select 'All seven' as country, use_case, sum(usd_low), sum(usd_base), sum(usd_high)
    from {{ ref('fct_country_use_case_estimate') }}
    group by use_case

)

select
    country,
    use_case,
    round(usd_low)                                      as usd_low,
    round(usd_base)                                     as usd_base,
    round(usd_high)                                     as usd_high,
    round(safe_divide(usd_low, sum(usd_base) over (partition by country)), 3)
                                                        as share_low,
    round(safe_divide(usd_base, sum(usd_base) over (partition by country)), 3)
                                                        as share_base,
    round(safe_divide(usd_high, sum(usd_base) over (partition by country)), 3)
                                                        as share_high
from rows_all
order by if(country = 'All seven', 0, 1), country, usd_base desc
