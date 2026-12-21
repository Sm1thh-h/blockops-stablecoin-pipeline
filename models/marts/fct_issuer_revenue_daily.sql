{{ config(materialized='table') }}

/*
  Issuer layer: reserve income that Tether and Circle earn on USDT and USDC held in the
  wallets of entities in entity_registry. Only USD-backed coins are counted, and bridged
  versions count with the coin they represent.

  One row = one issuer x holding entity x chain x stablecoin x day x revenue line.

  Revenue lines:
    reserve_income_retained              kept by the issuer
    reserve_income_paid_to_distributors  passed on to partners (mostly Coinbase for USDC)

  Daily income = balance x yearly yield / 365. Sum the rows to get the window total.

  Balance: the daily balance from stg_arkham__entity_balance_daily (Arkham portfolio time
  series). Where an entity has no daily balance loaded, the latest snapshot from
  stg_arkham_stablecoin_balances is used for every day instead, moved down and up by the
  largest running net flow in the window for the low and high case. balance_basis says
  which one a row uses.

  This covers coins sitting in known entity wallets only. Coins African users hold in their
  own wallets or on foreign exchanges are not here, so it is a floor on the issuer layer.
*/

with daily_balances as (

    select
        entity_slug,
        chain,
        stablecoin,
        balance_date                                    as activity_date,
        balance_usd
    from {{ ref('stg_arkham__entity_balance_daily') }}

),

snapshot_balances as (

    select
        entity_slug,
        blockchain                                      as chain,
        reporting_group                                 as stablecoin,
        sum(balance_usd)                                as snapshot_balance_usd,
        max(pulled_at)                                  as balance_snapshot_at
    from {{ ref('stg_arkham_stablecoin_balances') }}
    where reporting_group in ('USDT', 'USDC')
      and lower(cast(include_in_stablecoin_total as string)) = 'true'
      -- only entities with no daily balances fall back to the snapshot
      and entity_slug not in (select distinct entity_slug from daily_balances)
    group by 1, 2, 3

),

running_net as (

    select
        entity_slug,
        chain,
        stablecoin,
        sum(inflow_usd - outflow_usd) over (
            partition by entity_slug, chain, stablecoin
            order by activity_date
        )                                               as cumulative_net_flow_usd
    from {{ ref('int_arkham_entity_stablecoin_daily') }}

),

balance_swing as (

    select
        entity_slug,
        chain,
        stablecoin,
        max(abs(cumulative_net_flow_usd))               as max_balance_swing_usd
    from running_net
    group by 1, 2, 3

),

days as (

    select day as activity_date
    from unnest(generate_date_array(
        date '{{ var("study_start_date") }}', date '{{ var("study_end_date") }}'
    )) as day

),

balances as (

    -- measured daily balance: low, base and high are the same, only the yield varies
    select
        entity_slug, chain, stablecoin, activity_date,
        balance_usd                                     as balance_usd_low,
        balance_usd                                     as balance_usd_base,
        balance_usd                                     as balance_usd_high,
        cast(null as timestamp)                         as balance_snapshot_at,
        'arkham_daily_balance'                          as balance_basis
    from daily_balances

    union all

    select
        b.entity_slug, b.chain, b.stablecoin, d.activity_date,
        greatest(b.snapshot_balance_usd - coalesce(s.max_balance_swing_usd, 0), 0),
        b.snapshot_balance_usd,
        b.snapshot_balance_usd + coalesce(s.max_balance_swing_usd, 0),
        b.balance_snapshot_at,
        'arkham_snapshot_used_for_every_day'
    from snapshot_balances as b
    cross join days as d
    left join balance_swing as s
        on  s.entity_slug = b.entity_slug
        and s.chain       = b.chain
        and s.stablecoin  = b.stablecoin

),

assumptions as (

    select
        stablecoin,
        issuer,
        max(if(metric = 'reserve_yield', rate_low, null))       as yield_low,
        max(if(metric = 'reserve_yield', rate_base, null))      as yield_base,
        max(if(metric = 'reserve_yield', rate_high, null))      as yield_high,
        max(if(metric = 'distributor_share', rate_low, null))   as share_low,
        max(if(metric = 'distributor_share', rate_base, null))  as share_base,
        max(if(metric = 'distributor_share', rate_high, null))  as share_high,
        max(if(metric = 'reserve_yield', earner_ownership, null))      as issuer_ownership,
        max(if(metric = 'distributor_share', earner_ownership, null))  as distributor_ownership,
        max(if(metric = 'reserve_yield', confidence, null))     as yield_confidence,
        string_agg(distinct source_url, '; ')                   as source_urls
    from {{ ref('issuer_yield_assumptions') }}
    group by 1, 2

),

gross as (

    select
        b.entity_slug,
        b.chain,
        b.stablecoin,
        b.activity_date,
        a.issuer,
        a.issuer_ownership,
        a.distributor_ownership,
        a.yield_low, a.yield_base, a.yield_high,
        a.share_low, a.share_base, a.share_high,
        a.yield_confidence,
        a.source_urls,
        b.balance_snapshot_at,
        b.balance_basis,
        b.balance_usd_low,
        b.balance_usd_base,
        b.balance_usd_high
    from balances as b
    inner join assumptions as a
        on a.stablecoin = b.stablecoin

),

gross_income as (

    select
        *,
        balance_usd_low  * yield_low  / 365             as gross_usd_low,
        balance_usd_base * yield_base / 365             as gross_usd_base,
        balance_usd_high * yield_high / 365             as gross_usd_high
    from gross

),

lines as (

    -- issuer keeps what it does not pay out, so its low uses the highest payout share
    select
        *,
        issuer                                          as earner_name,
        issuer_ownership                                as earner_ownership,
        'reserve_income_retained'                       as revenue_line,
        gross_usd_low  * (1 - share_high)               as revenue_usd_low,
        gross_usd_base * (1 - share_base)               as revenue_usd_base,
        gross_usd_high * (1 - share_low)                as revenue_usd_high
    from gross_income

    union all

    select
        *,
        concat(issuer, ' distributors')                 as earner_name,
        distributor_ownership                           as earner_ownership,
        'reserve_income_paid_to_distributors'           as revenue_line,
        gross_usd_low  * share_low                      as revenue_usd_low,
        gross_usd_base * share_base                     as revenue_usd_base,
        gross_usd_high * share_high                     as revenue_usd_high
    from gross_income

)

select
    l.earner_name,
    l.earner_ownership,
    'Stablecoin Issuer'                                 as value_chain_layer,
    l.revenue_line,
    l.entity_slug                                       as holding_entity_slug,
    r.entity_name                                       as holding_entity_name,
    r.ownership_classification                          as holding_entity_ownership,
    l.chain,
    l.stablecoin,
    l.activity_date,
    l.balance_usd_low,
    l.balance_usd_base,
    l.balance_usd_high,
    l.yield_low,
    l.yield_base,
    l.yield_high,
    l.share_low                                         as distributor_share_low,
    l.share_base                                        as distributor_share_base,
    l.share_high                                        as distributor_share_high,
    l.revenue_usd_low,
    l.revenue_usd_base,
    l.revenue_usd_high,
    l.balance_snapshot_at,
    l.balance_basis,
    -- daily balances are measured, so Medium; a snapshot reused for every day stays Low
    if(l.balance_basis = 'arkham_daily_balance' and l.yield_confidence != 'Low',
       'Medium', 'Low')                                 as confidence_rating,
    l.source_urls                                       as rate_source_urls,
    '{{ var("assumption_version", "v1") }}'             as assumption_version
from lines as l
left join {{ ref('entity_registry') }} as r
    on r.entity_slug = l.entity_slug
