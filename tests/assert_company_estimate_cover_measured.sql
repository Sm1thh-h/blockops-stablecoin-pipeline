-- A country's high estimate must not be below what was already measured there.
select *
from {{ ref('fct_country_stablecoin_estimate') }}
where measured_inflow_usd > stablecoin_inflow_usd_high
