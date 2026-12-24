-- The use cases of a country must add up to its inflow.
select u.country, sum(u.usd_base) as use_case_usd, any_value(i.stablecoin_inflow_usd_base) as inflow_usd
from {{ ref('fct_country_use_case_estimate') }} as u
inner join {{ ref('fct_country_stablecoin_estimate') }} as i
    on i.country = u.country
group by u.country
having abs(sum(u.usd_base) - any_value(i.stablecoin_inflow_usd_base)) > 1
