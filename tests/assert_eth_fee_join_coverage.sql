-- warns when under 95% of ethereum USDT/USDC transfers found their transaction fee
{{ config(severity='warn') }}

select
    sum(transfers_with_fee) / sum(transfer_count)   as fee_coverage
from {{ ref('int_eth__daily_fee_per_transfer') }}
having sum(transfers_with_fee) / sum(transfer_count) < 0.95