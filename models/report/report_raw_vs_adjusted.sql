-- Raw against adjusted volume by chain and stablecoin, and what each rule removed.
-- adjustment_reason 'none' is the adjusted volume.
select
    chain,
    stablecoin,
    adjustment_reason,
    sum(transfer_count)                                     as transfers,
    round(sum(volume_usd))                                  as volume_usd,
    round(safe_divide(
        sum(volume_usd),
        sum(sum(volume_usd)) over (partition by chain, stablecoin)
    ), 4)                                                   as share_of_raw
from {{ ref('fct_transfer_daily') }}
group by 1, 2, 3
order by chain, stablecoin, volume_usd desc
