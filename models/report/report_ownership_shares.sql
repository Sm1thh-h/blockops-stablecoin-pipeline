-- Base revenue by who earns it, under three views of the ownership shares.
--   before     owners as they were before revenue_owner_shares
--   supported  what a source supports. This is the view in the revenue map
--   wide       also counts owners that are only inferred. A test, not a result
-- Total revenue is the same in all three.
with estimate as (

    select country, value_chain_layer, earner_ownership, revenue_usd_base
    from {{ ref('fct_country_revenue_estimate') }}

),

-- the two layers whose owners change between the views
pools as (

    select country, value_chain_layer, sum(revenue_usd_base) as pool_usd
    from estimate
    where value_chain_layer in ('Exchange', 'FX / off-ramp')
    group by 1, 2

),

split as (

    select s.owner_view, p.pool_usd, s.african_share, s.foreign_share, s.local_trader_share
    from pools as p
    inner join {{ ref('revenue_owner_shares') }} as s
        on  s.country = p.country
        and s.value_chain_layer = p.value_chain_layer

),

fixed as (

    select earner_ownership, revenue_usd_base as usd
    from {{ ref('fct_revenue_attribution') }}
    union all
    select earner_ownership, revenue_usd_base
    from estimate
    where value_chain_layer not in ('Exchange', 'FX / off-ramp')

),

views as (

    select distinct owner_view from {{ ref('revenue_owner_shares') }}

),

all_rows as (

    select v.owner_view, f.earner_ownership, f.usd
    from fixed as f
    cross join views as v
    union all
    select owner_view, 'African', pool_usd * african_share from split
    union all
    select owner_view, 'Foreign', pool_usd * foreign_share from split
    union all
    select owner_view, 'Local P2P traders', pool_usd * local_trader_share from split
    union all
    select owner_view, 'Unknown', pool_usd * (1 - african_share - foreign_share - local_trader_share)
    from split

),

grouped as (

    select owner_view, earner_ownership, sum(usd) as usd
    from all_rows
    group by 1, 2

)

select
    owner_view,
    earner_ownership,
    round(usd)                                          as revenue_base,
    round(safe_divide(usd, sum(usd) over (partition by owner_view)), 3)
                                                        as share_of_total,
    -- share where the owner is known
    if(earner_ownership = 'Unknown', null,
       round(safe_divide(usd, sum(if(earner_ownership = 'Unknown', 0, usd)) over (partition by owner_view)), 3))
                                                        as share_of_known
from grouped
where usd > 0.5
order by owner_view, revenue_base desc
