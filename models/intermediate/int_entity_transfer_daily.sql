-- on-chain activity of the registry companies, counted from single transfers.
-- one row per entity, chain, stablecoin and day. A transfer between two registry companies
-- counts once for each of them.
-- only wallets in dim_entity_wallets are seen, so compare with the Arkham totals in
-- report_transfer_coverage before relying on a figure.
{{ config(materialized='table') }}

with sides as (

    select
        receiver_entity_slug                                as entity_slug,
        'in'                                                as direction,
        sender_address                                      as other_address,
        sender_entity_type                                  as other_entity_type,
        *
    from {{ ref('fct_stablecoin_transfers') }}
    where receiver_entity_slug is not null
      and transfer_classification != 'internal_transfer'

    union all

    select
        sender_entity_slug                                  as entity_slug,
        'out'                                               as direction,
        receiver_address                                    as other_address,
        receiver_entity_type                                as other_entity_type,
        *
    from {{ ref('fct_stablecoin_transfers') }}
    where sender_entity_slug is not null
      and transfer_classification != 'internal_transfer'

)

select
    entity_slug,
    chain,
    stablecoin,
    block_date                                              as activity_date,
    sum(if(direction = 'in', amount_usd, 0))                as inflow_usd,
    sum(if(direction = 'out', amount_usd, 0))               as outflow_usd,
    countif(direction = 'in')                               as inflow_count,
    countif(direction = 'out')                              as outflow_count,
    -- wallets, not people: one person can use many, and one wallet can serve many people
    count(distinct if(direction = 'in' and amount_usd >= {{ var('adjusted_min_transfer_usd', 0.01) }}, other_address, null))
                                                            as active_sending_wallets,
    count(distinct if(direction = 'out' and amount_usd >= {{ var('adjusted_min_transfer_usd', 0.01) }}, other_address, null))
                                                            as active_receiving_wallets,
    sum(if(other_entity_type = 'bridge', amount_usd, 0))    as bridge_flow_usd
from sides
group by 1, 2, 3, 4
