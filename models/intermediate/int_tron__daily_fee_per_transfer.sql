-- average network fee per stablecoin transfer on tron, per day and coin
-- used to price the transfer counts in the Arkham data, which has counts but no fees.
-- reads every transfer but only stores one row per day and coin.
{{ config(materialized='table') }}

with transfers as (
    select
        transaction_hash,
        stablecoin,
        date(block_timestamp) as block_date,
        -- a transaction can hold more than one stablecoin transfer, so its fee is split evenly
        count(*) over (partition by transaction_hash) as transfers_in_tx
    from {{ ref('stg_tron__stablecoin_transfers') }}
),

fees as (
    select transaction_hash, fee_trx
    from {{ ref('stg_tron__tx_fees') }}
),

prices as (
    select price_date, usd_price as trx_usd
    from {{ ref('token_price_daily') }}
    where token = 'TRX'
)

select
    t.block_date,
    t.stablecoin,
    count(*)                                                        as transfer_count,
    countif(f.transaction_hash is not null)                         as transfers_with_fee,
    sum(f.fee_trx / t.transfers_in_tx)                              as fee_trx_total,
    sum(f.fee_trx / t.transfers_in_tx * p.trx_usd)                  as fee_usd_total,
    safe_divide(sum(f.fee_trx / t.transfers_in_tx),
                countif(f.transaction_hash is not null))            as avg_fee_trx_per_transfer,
    safe_divide(sum(f.fee_trx / t.transfers_in_tx * p.trx_usd),
                countif(f.transaction_hash is not null))            as avg_fee_usd_per_transfer,
    any_value(p.trx_usd)                                            as trx_usd
from transfers as t
left join fees as f
    on f.transaction_hash = t.transaction_hash
left join prices as p
    on p.price_date = t.block_date
group by 1, 2
