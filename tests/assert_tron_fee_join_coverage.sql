-- warns if fewer than 95% of tron transfers found their fee row, which would point to a
-- hash format mismatch between the two raw tables or a gap in the fee extract
{{ config(severity='warn') }}

with coverage as (
    select
        sum(transfer_count)                                     as transfers,
        sum(transfers_with_fee)                                 as transfers_with_fee
    from {{ ref('int_tron__daily_fee_per_transfer') }}
)

select
    transfers,
    transfers_with_fee,
    safe_divide(transfers_with_fee, transfers)                  as share_with_fee
from coverage
where safe_divide(transfers_with_fee, transfers) < 0.95
