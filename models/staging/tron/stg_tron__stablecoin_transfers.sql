-- one row per USDT/USDC transfer on tron
{{ config(materialized='view') }}

with logs as (
    select *
    from {{ source('raw_tron', 'stablecoin_logs') }}
    -- dates come from vars in dbt_project.yml
    where date(block_timestamp) between '{{ var("study_start_date") }}' and '{{ var("study_end_date") }}'
)

select
    block_timestamp,
    block_number,
    transaction_hash,
    log_index,                     -- position of the event in the tx, makes each row unique
    'tron' as chain,
    address as token_contract,     -- contract that emitted the transfer
    case address
        when '0xa614f803b6fd780986a42c78ec9c7f77e6ded13c' then 'USDT'
        when '0x3487b63d30b5b2c87fb7ffa8bcfade38eaac1abe' then 'USDC'
    end as stablecoin,
    case address
        when '0xa614f803b6fd780986a42c78ec9c7f77e6ded13c' then 'Tether'
        when '0x3487b63d30b5b2c87fb7ffa8bcfade38eaac1abe' then 'Circle'
    end as issuer,
    -- topics[1] = sender, topics[2] = receiver, padded to 32 bytes
    -- take the last 40 hex chars and add tron's 41 prefix
    lower(concat('41', substr(topics[safe_offset(1)], 27))) as sender_address_hex,
    lower(concat('41', substr(topics[safe_offset(2)], 27))) as receiver_address_hex,
    -- amount sits in data as hex, 6 decimals for both coins
    coalesce(safe_cast(concat('0x', nullif(ltrim(substr(data, 3), '0'), '')) as int64), 0) / 1e6 as amount_native,
    'google_bigquery' as data_source
from logs