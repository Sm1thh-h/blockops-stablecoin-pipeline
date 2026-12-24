-- fails if any revenue row has no base figure, its low / base / high are out of order,
-- or its ownership is outside the four groups the report uses
select *
from {{ ref('fct_revenue_attribution') }}
where revenue_usd_base is null
   or revenue_usd_low  > revenue_usd_base
   or revenue_usd_base > revenue_usd_high
   or earner_ownership not in ('African', 'Foreign', 'Decentralised', 'Unknown')
