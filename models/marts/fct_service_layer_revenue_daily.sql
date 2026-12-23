{{ config(materialized='table') }}

/*
  Wallet/custody, infrastructure and compliance revenue earned on the registry entities'
  activity. These layers leave no trace on-chain, so every line is volume or balance x an
  assumed rate from the service_layer_assumptions seed. All lines are Low confidence and
  the earner is not attributed to a named company (ownership Unknown).

  One row = one day x assumption x registry entity.

  Volume bases:
    entity_outflow    USDT/USDC sent out by the entity (Arkham histogram)
    entity_balance    USDT/USDC held by the entity (Arkham daily balances)
    adjusted_volume   adjusted on-chain volume (fct_entity_stablecoin_daily)
    per_institution   one contract for each entity with flow in the window
*/

with outflow as (

    select
        entity_slug,
        activity_date,
        sum(outflow_usd)                                as base_usd
    from {{ ref('int_arkham_entity_stablecoin_daily') }}
    group by 1, 2

),

balance as (

    select
        entity_slug,
        balance_date                                    as activity_date,
        sum(balance_usd)                                as base_usd
    from {{ ref('stg_arkham__entity_balance_daily') }}
    group by 1, 2

),

adjusted as (

    select
        entity_slug,
        period_covered                                  as activity_date,
        sum(adjusted_volume_usd)                        as base_usd
    from {{ ref('fct_entity_stablecoin_daily') }}
    where period_grain = 'day'
    group by 1, 2

),

institutions as (

    -- every day of the window for each entity that moved stablecoins in it
    select
        o.entity_slug,
        d                                               as activity_date,
        1.0                                             as base_usd
    from (select distinct entity_slug from outflow where base_usd > 0) as o
    cross join unnest(generate_date_array(
        date('{{ var("study_start_date") }}'), date('{{ var("study_end_date") }}'))) as d

),

bases as (

    select 'entity_outflow'  as volume_basis, * from outflow
    union all
    select 'entity_balance'  as volume_basis, * from balance
    union all
    select 'adjusted_volume' as volume_basis, * from adjusted
    union all
    select 'per_institution' as volume_basis, * from institutions

),

priced as (

    select
        b.activity_date,
        a.assumption_id,
        a.value_chain_layer,
        a.revenue_line,
        a.earner_name,
        a.earner_ownership,
        b.entity_slug,
        b.volume_basis,
        b.base_usd,
        -- bps on volume, bps a year on balances, dollars a year per institution
        case a.unit
            when 'bps'          then 1 / 10000
            when 'bps_per_year' then 1 / 10000 / 365
            when 'usd_per_year' then 1 / 365
        end                                             as unit_factor,
        a.rate_low,
        a.rate_base,
        a.rate_high,
        a.confidence
    from bases as b
    inner join {{ ref('service_layer_assumptions') }} as a
        on a.volume_basis = b.volume_basis

)

select
    activity_date,
    assumption_id,
    value_chain_layer,
    revenue_line,
    earner_name,
    earner_ownership,
    entity_slug                                         as flow_entity_slug,
    'not_applicable'                                    as chain,
    'USDT+USDC'                                         as stablecoin,
    volume_basis,
    base_usd,
    base_usd * rate_low  * unit_factor                  as revenue_usd_low,
    base_usd * rate_base * unit_factor                  as revenue_usd_base,
    base_usd * rate_high * unit_factor                  as revenue_usd_high,
    confidence                                          as confidence_rating
from priced
where base_usd > 0