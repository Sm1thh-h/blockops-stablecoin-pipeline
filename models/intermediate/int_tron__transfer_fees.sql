-- one row per USDT/USDC transfer on tron where the sender or receiver is in the label seed,
-- with both labels and the transfer's share of the network fee.
-- unlabelled transfers (most of tron) are left out; daily fee averages come from
-- int_tron__daily_fee_per_transfer, which reads every transfer.
{{ config(
    materialized='table',
    partition_by={'field': 'block_date', 'data_type': 'date'},
    cluster_by=['stablecoin', 'sender_entity_slug', 'receiver_entity_slug']
) }}

with transfers as (
    select
        *,
        date(block_timestamp) as block_date,
        -- a transaction can hold more than one stablecoin transfer, so its fee is split evenly
        count(*) over (partition by transaction_hash) as transfers_in_tx
    from {{ ref('stg_tron__stablecoin_transfers') }}
),

fees as (
    select transaction_hash, from_address as fee_payer, fee_trx
    from {{ ref('stg_tron__tx_fees') }}
),

prices as (
    select price_date, usd_price as trx_usd
    from {{ ref('token_price_daily') }}
    where token = 'TRX'
),

labels as (
    -- the label seed uses company names; slug them the same way as entity_registry
    select
        lower(address_hex)                              as address_hex,
        entity_name,
        lower(replace(trim(entity_name), ' ', '-'))     as entity_slug,
        entity_type,
        region,
        confidence                                      as label_confidence
    from {{ ref('tron_address_labels') }}
)

select
    t.block_date,
    t.block_timestamp,
    t.transaction_hash,
    t.log_index,
    t.stablecoin,
    t.issuer,
    t.amount_native,
    t.amount_native                                     as amount_usd,   -- USDT and USDC treated as 1 USD
    t.sender_address_hex,
    t.receiver_address_hex,

    s.entity_slug                                       as sender_entity_slug,
    s.entity_name                                       as sender_entity_name,
    s.entity_type                                       as sender_entity_type,
    s.region                                            as sender_region,
    r.entity_slug                                       as receiver_entity_slug,
    r.entity_name                                       as receiver_entity_name,
    r.entity_type                                       as receiver_entity_type,
    r.region                                            as receiver_region,

    f.fee_payer,
    f.transaction_hash is not null                      as has_fee_row,
    f.fee_trx / t.transfers_in_tx                       as fee_trx,
    f.fee_trx / t.transfers_in_tx * p.trx_usd           as fee_usd,     -- upper bound, staked energy pays less
    p.trx_usd
from transfers as t
left join fees as f
    on f.transaction_hash = t.transaction_hash
left join prices as p
    on p.price_date = t.block_date
left join labels as s
    on s.address_hex = t.sender_address_hex
left join labels as r
    on r.address_hex = t.receiver_address_hex
where s.address_hex is not null
   or r.address_hex is not null
