-- every USDT/USDC transfer on tron and ethereum in one shape, before labels.
-- one row per transfer event: chain + transaction_hash + log_index.
-- tron addresses are 41-prefixed hex, ethereum addresses are 0x-prefixed, both lowercase.
{{ config(materialized='view') }}

select
    block_timestamp,
    date(block_timestamp)                               as block_date,
    chain,
    transaction_hash,
    log_index,
    lower(token_contract)                               as token_contract,
    stablecoin,
    issuer,
    sender_address_hex                                  as sender_address,
    receiver_address_hex                                as receiver_address,
    cast(amount_native as float64)                      as amount_native,
    'google_bigquery_tron'                              as data_source
from {{ ref('stg_tron__stablecoin_transfers') }}

union all

select
    block_timestamp,
    date(block_timestamp)                               as block_date,
    chain,
    transaction_hash,
    log_index,
    lower(token_address)                                as token_contract,
    case lower(token_address)
        when '0xdac17f958d2ee523a2206206994597c13d831ec7' then 'USDT'
        when '0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48' then 'USDC'
    end                                                 as stablecoin,
    case lower(token_address)
        when '0xdac17f958d2ee523a2206206994597c13d831ec7' then 'Tether'
        when '0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48' then 'Circle'
    end                                                 as issuer,
    lower(from_address)                                 as sender_address,
    lower(to_address)                                   as receiver_address,
    -- both coins have 6 decimals
    cast(transfer_amount_raw as float64) / 1e6          as amount_native,
    'google_bigquery_ethereum'                          as data_source
from {{ ref('stg_eth__token_transfers') }}
