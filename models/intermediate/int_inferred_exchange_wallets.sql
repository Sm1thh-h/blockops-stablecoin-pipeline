-- exchange collection wallets found from on-chain behaviour.
-- customers pay into their own deposit address, and the exchange sweeps those addresses into a
-- few wallets it controls. An unlabelled address that receives from several known deposit
-- addresses of one exchange, and of no other company, is taken to be one of those wallets.
-- needed for VALR on ethereum, where only its deposit addresses are labelled.
{{ config(materialized='table') }}

with labels as (

    select * from {{ ref('int_wallet_labels') }}

),

sweeps as (

    select
        t.chain,
        t.receiver_address                                  as address,
        s.entity_key,
        t.sender_address,
        t.amount_native
    from {{ ref('int_stablecoin_transfers') }} as t
    inner join labels as s
        on  s.chain = t.chain
        and s.address = t.sender_address
        and s.address_role = 'deposit_address'
    left join labels as r
        on  r.chain = t.chain
        and r.address = t.receiver_address
    where r.address is null
      and t.amount_native > 0

)

select
    chain,
    address,
    min(s.entity_key)                                         as entity_key,
    count(distinct sender_address)                          as deposit_addresses,
    count(*)                                                as sweep_transfers,
    sum(amount_native)                                      as swept_usd
from sweeps as s
group by 1, 2
having count(distinct s.entity_key) = 1
   and count(distinct s.sender_address) >= {{ var('hot_wallet_min_deposit_addresses', 3) }}
