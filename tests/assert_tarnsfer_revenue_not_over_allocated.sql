-- fails if the per-transfer allocation gives a company more revenue on a day than
-- fct_revenue_attribution has for it (network fees left out, they are measured per transfer)
with allocated as (
    select flow_entity_slug, block_date, sum(total_revenue_estimate_base) as usd
    from {{ ref('fct_transfer_revenue_attribution') }}
    group by 1, 2
),

source_revenue as (
    select flow_entity_slug, activity_date, sum(revenue_usd_base) as usd
    from {{ ref('fct_revenue_attribution') }}
    where value_chain_layer != 'Network'
    group by 1, 2
)

select a.flow_entity_slug, a.block_date, a.usd as allocated_usd, s.usd as source_usd
from allocated as a
left join source_revenue as s
    on s.flow_entity_slug = a.flow_entity_slug and s.activity_date = a.block_date
where s.usd is null or abs(a.usd - s.usd) > 0.01
