-- fails if a trading_fee row has no base revenue or the low / base / high are out of order
select *
from {{ ref('fct_daily_revenue') }}
where revenue_line = 'trading_fee'
  and (
        revenue_usd_base is null
     or revenue_usd_low  > revenue_usd_base
     or revenue_usd_base > revenue_usd_high
  )