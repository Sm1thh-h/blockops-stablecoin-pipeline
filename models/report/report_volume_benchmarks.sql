-- Pipeline totals for the study window next to published volumes, all scaled to 30 days.
-- Most published figures cover every chain and coin, so compare adjusted_share_of_raw across
-- sources, and compare raw volume only on the same chain.
with pipeline as (

    select
        'This project'                                      as source,
        coalesce(chain, 'tron + ethereum')                  as scope_chain,
        'USDT + USDC'                                       as scope_stablecoins,
        concat('{{ var("study_start_date") }}', ' to ', '{{ var("study_end_date") }}')
                                                            as period_label,
        sum(volume_usd)                                     as raw_usd,
        sum(if(is_adjusted_volume, volume_usd, 0))          as adjusted_usd,
        date_diff(date '{{ var("study_end_date") }}', date '{{ var("study_start_date") }}', day) + 1
                                                            as period_days,
        'High'                                              as confidence_rating
    from {{ ref('fct_transfer_daily') }}
    group by rollup(chain)

),

published as (

    select
        source, scope_chain, scope_stablecoins, period_label,
        sum(if(volume_basis = 'raw', volume_usd, null))      as raw_usd,
        sum(if(volume_basis = 'adjusted', volume_usd, null)) as adjusted_usd,
        max(period_days)                                    as period_days,
        max(confidence)                                     as confidence_rating
    from {{ ref('global_volume_benchmarks') }}
    group by 1, 2, 3, 4

)

select
    source,
    scope_chain,
    scope_stablecoins,
    period_label,
    round(raw_usd / period_days * 30)                       as raw_usd_per_30_days,
    round(adjusted_usd / period_days * 30)                  as adjusted_usd_per_30_days,
    round(safe_divide(adjusted_usd, raw_usd), 3)            as adjusted_share_of_raw,
    confidence_rating
from (
    select * from pipeline
    union all
    select * from published
)
order by if(source = 'This project', 0, 1), source, scope_chain, period_label
