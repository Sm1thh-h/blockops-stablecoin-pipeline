-- fails if transfers were lost or added between staging and the fact table.
-- skipped when transfer_scope is 'labelled', because that setting drops transfers on purpose
with staged as (
    select chain, stablecoin, count(*) as transfers, sum(amount_native) as usd
    from {{ ref('int_stablecoin_transfers') }}
    group by 1, 2
),

fact as (
    select chain, stablecoin, sum(transfer_count) as transfers, sum(volume_usd) as usd
    from {{ ref('fct_transfer_daily') }}
    group by 1, 2
)

select s.chain, s.stablecoin, s.transfers as staged_transfers, f.transfers as fact_transfers,
       s.usd as staged_usd, f.usd as fact_usd
from staged as s
left join fact as f
    on f.chain = s.chain and f.stablecoin = s.stablecoin
where '{{ var("transfer_scope", "all") }}' = 'all'
  and (f.transfers is null
       or s.transfers != f.transfers
       or abs(s.usd - f.usd) > greatest(1, s.usd * 1e-9))
