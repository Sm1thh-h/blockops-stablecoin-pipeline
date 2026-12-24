-- The report total must equal measured + estimated, and measured must be unchanged.
with map as (
    select sum(revenue_base) as total, sum(measured_base) as measured
    from {{ ref('report_revenue_map') }}
),
measured as (
    select sum(revenue_usd_base) as v from {{ ref('fct_revenue_attribution') }}
),
estimated as (
    select sum(revenue_usd_base) as v from {{ ref('fct_country_revenue_estimate') }}
)
select map.*, measured.v as attribution_base, estimated.v as estimate_base
from map
cross join measured
cross join estimated
where abs(map.measured - measured.v) > 50
   or abs(map.total - measured.v - estimated.v) > 50
