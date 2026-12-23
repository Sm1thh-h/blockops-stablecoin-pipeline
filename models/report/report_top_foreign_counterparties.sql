-- Counterparties counted as foreign only because Arkham names an owner that is not in
-- entity_registry or the Tron label seed (an Arkham entity or an exchange deposit address).
-- Check the list for any African firm and add it to the registry.
select
    counterparty_owner_id,
    counterparty_owner_name,
    region_basis,
    round(sum(usd))                         as usd,
    sum(transaction_count)                  as transactions
from {{ ref('fct_counterparty_flows') }}
where region_basis in ('assumed_foreign_arkham_entity', 'assumed_foreign_deposit_address')
group by 1, 2, 3
order by usd desc
limit 50
