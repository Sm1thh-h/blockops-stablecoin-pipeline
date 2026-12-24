-- fails if the daily revenue rows do not add back to the window flows they were spread from
{{ config(severity='warn') }}

with source_flow as (
    select sum(usd) as usd
    from {{ ref('fct_counterparty_flows') }}
    where counterparty_region in ('african', 'foreign')
),

spread_flow as (
    select sum(flow_usd) as usd
    from {{ ref('fct_counterparty_revenue_daily') }}
)

select s.usd as source_usd, d.usd as spread_usd
from source_flow as s
cross join spread_flow as d
where abs(s.usd - d.usd) > 1
