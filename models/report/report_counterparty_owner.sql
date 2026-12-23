-- Who each entity sent to and received from in the study window, by counterparty owner.
-- Own deposit addresses are the entity sweeping customer deposits into its hot wallets,
-- so share_excl_own is the split of flow with outside parties.
with owners as (
    select
        entity_name,
        flow,
        -- group on the owner id: the same owner can come back as "Luno" (from a label)
        -- or "luno" (from depositServiceID)
        coalesce(counterparty_owner_id, 'unlabelled')      as owner_key,
        coalesce(min(counterparty_owner_name), 'unlabelled') as counterparty_owner,
        counterparty_region,
        region_basis,
        sum(usd)                                            as usd,
        sum(transaction_count)                              as transactions
    from {{ ref('fct_counterparty_flows') }}
    group by entity_name, flow, owner_key, counterparty_region, region_basis
)

select
    entity_name,
    flow,
    counterparty_owner,
    counterparty_region,
    region_basis,
    round(usd)                                              as usd,
    transactions,
    round(safe_divide(
        if(counterparty_region = 'own_wallets', null, usd),
        sum(if(counterparty_region = 'own_wallets', 0, usd)) over (partition by entity_name, flow)
    ), 3)                                                   as share_excl_own
from owners
order by entity_name, flow, usd desc
