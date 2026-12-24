-- fails if the fact table has the same transfer twice (duplicate raw loads, or two labels
-- for one address)
select chain, transaction_hash, log_index, count(*) as row_count
from {{ ref('fct_stablecoin_transfers') }}
group by 1, 2, 3
having count(*) > 1
