-- average network fee per USDT/USDC transfer on ethereum, per day and coin.
-- same method as int_tron__daily_fee_per_transfer: used to price the ethereum transfer
-- counts in the Arkham data, which has counts but no fees.
-- a transaction can hold more than one stablecoin transfer (batch payouts, swaps), so its
-- fee is split evenly across them. Swaps and other contract calls cost more gas than a
-- plain transfer, so the average leans high.
{{ config(materialized='table') }}

with transfers as (
    select
        transaction_hash,
        case token_address
            when lower('0xdAC17F958D2ee523a2206206994597C13D831ec7') then 'USDT'
            when lower('0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48') then 'USDC'
        end                                                         as stablecoin,
        date(block_timestamp)                                       as block_date,
        count(*) over (partition by transaction_hash)               as transfers_in_tx
    from {{ ref('stg_eth__token_transfers') }}
),

fees as (
    select transaction_hash, fee_eth
    from {{ ref('stg_eth__transaction') }}
),

prices as (
    select price_date, usd_price as eth_usd
    from {{ ref('token_price_daily') }}
    where token = 'ETH'
)

select
    t.block_date,
    t.stablecoin,
    count(*)                                                        as transfer_count,
    countif(f.transaction_hash is not null)                         as transfers_with_fee,
    sum(cast(f.fee_eth as float64) / t.transfers_in_tx)             as fee_eth_total,
    sum(cast(f.fee_eth as float64) / t.transfers_in_tx * p.eth_usd) as fee_usd_total,
    safe_divide(sum(cast(f.fee_eth as float64) / t.transfers_in_tx),
                countif(f.transaction_hash is not null))            as avg_fee_eth_per_transfer,
    safe_divide(sum(cast(f.fee_eth as float64) / t.transfers_in_tx * p.eth_usd),
                countif(f.transaction_hash is not null))            as avg_fee_usd_per_transfer,
    any_value(p.eth_usd)                                            as eth_usd
from transfers as t
left join fees as f
    on f.transaction_hash = t.transaction_hash
left join prices as p
    on p.price_date = t.block_date
group by 1, 2
