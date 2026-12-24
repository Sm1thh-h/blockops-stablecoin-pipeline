-- What stablecoin transfers were for (brief question 2), as far as labels allow.
-- scope: 'All tron and ethereum transfers' is the whole market; 'African companies' keeps
-- transfers with a labelled African company on at least one side.
-- With transfer_scope = 'labelled' the first scope is no longer the whole market.
with daily as (

    select * from {{ ref('fct_transfer_daily') }}

),

scoped as (

    select 'All tron and ethereum transfers' as scope, * from daily
    union all
    select 'African companies' as scope, * from daily where african_entity != 'none'

),

totals as (

    select
        scope,
        use_case,
        sum(transfer_count)                                 as transfers,
        sum(volume_usd)                                     as raw_volume_usd,
        sum(if(is_adjusted_volume, volume_usd, 0))          as adjusted_volume_usd
    from scoped
    group by 1, 2

)

select
    scope,
    use_case,
    transfers,
    round(raw_volume_usd)                                   as raw_volume_usd,
    round(adjusted_volume_usd)                              as adjusted_volume_usd,
    round(safe_divide(raw_volume_usd, sum(raw_volume_usd) over (partition by scope)), 4)
                                                            as share_of_raw,
    round(safe_divide(adjusted_volume_usd, sum(adjusted_volume_usd) over (partition by scope)), 4)
                                                            as share_of_adjusted,
    round(safe_divide(raw_volume_usd, transfers), 2)        as average_transfer_usd
from totals
order by scope, raw_volume_usd desc
