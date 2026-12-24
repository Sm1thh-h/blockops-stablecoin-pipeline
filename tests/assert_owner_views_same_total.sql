-- Changing who earns the revenue must not change how much there is.
with totals as (
    select owner_view, sum(revenue_base) as total
    from {{ ref('report_ownership_shares') }}
    group by 1
),
map as (
    select sum(revenue_base) as total from {{ ref('report_revenue_map') }}
)
select t.owner_view, t.total, map.total as map_total
from totals as t
cross join map
where abs(t.total - map.total) > 50
