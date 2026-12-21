-- network fee per stablecoin transaction on tron
{{ config(materialized='view') }}

select
    transaction_hash,
    CAST(block_timestamp AS DATE) AS block_date,
    from_address,                                  -- who paid the fee
    gas_used as energy_used,
    effective_gas_price as energy_price_sun,       -- 1 trx = 1,000,000 sun
    gas_used * effective_gas_price / 1e6 as fee_trx  -- upper bound, staked energy pays less
from {{ source('raw_tron', 'stablecoin_tx_fees') }}
where status = 1   -- successful txs only