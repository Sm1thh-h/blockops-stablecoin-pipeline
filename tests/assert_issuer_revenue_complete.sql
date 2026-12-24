-- fails if an issuer row has no base revenue or its low / base / high are out of order
select *
from {{ ref('fct_issuer_revenue_daily') }}
where revenue_usd_base is null
   or revenue_usd_low  > revenue_usd_base
   or revenue_usd_base > revenue_usd_high
