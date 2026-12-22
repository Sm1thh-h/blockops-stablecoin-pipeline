-- Arkham-labelled counterparties that are not in entity_registry or the Tron label seed.
-- They are counted as foreign; check the list for any African firm and add it to the registry.
select
    counterparty_entity_id,
    counterparty_entity_name,
    counterparty_entity_type,
    round(sum(usd))                         as usd
from {{ ref('fct_counterparty_flows') }}
where region_basis = 'assumed_foreign_arkham_entity'
group by 1, 2, 3
order by usd desc
limit 50