-- November stablecoin flow per entity, direction and counterparty region,
-- with the share of the entity's total flow that the top counterparties explain
select
    entity_name,
    flow,
    counterparty_region,
    region_basis,
    round(sum(usd))                         as usd,
    sum(transaction_count)                  as transactions,
    round(sum(share_of_entity_flow), 3)     as share_of_entity_flow
from {{ ref('fct_counterparty_flows') }}
group by 1, 2, 3, 4
order by entity_name, flow, usd desc
