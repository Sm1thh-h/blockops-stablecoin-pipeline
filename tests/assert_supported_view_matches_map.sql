-- The 'supported' view must give the same owners as the revenue map.
with map as (
    select earner_ownership, sum(revenue_base) as usd
    from {{ ref('report_revenue_map') }}
    group by 1
),
supported as (
    select earner_ownership, revenue_base as usd
    from {{ ref('report_ownership_shares') }}
    where owner_view = 'supported'
)
select coalesce(m.earner_ownership, s.earner_ownership) as earner_ownership, m.usd as map_usd, s.usd as view_usd
from map as m
full outer join supported as s
    on s.earner_ownership = m.earner_ownership
where abs(coalesce(m.usd, 0) - coalesce(s.usd, 0)) > 50
