{{ config(materialized='table') }}

/*
  Company-level view: one row per earner in fct_revenue_attribution for the study window,
  with its profile from the company_profiles seed.

  revenue_*_window   sum over the study window
  revenue_*_annual   window revenue x 365 / days in the window. A straight run-rate from
                     one month, not a forecast.
  flow_with_registry_usd
                     stablecoin flow the earner had with the registry entities in the window:
                     adjusted on-chain volume for the registry entities themselves, Arkham
                     counterparty flow for other firms. Null for issuers, networks and FX.
  implied_take_rate_bps
                     base window revenue / flow. Only a check on the assumptions, since most
                     revenue lines are priced on order-book volume or balances, not on flow.

  FX earners ("<exchange> order-book sellers") are not companies; they are grouped as
  one Unknown row per exchange and have no profile.
*/

{% set window_days = (modules.datetime.date.fromisoformat(var('study_end_date'))
                      - modules.datetime.date.fromisoformat(var('study_start_date'))).days + 1 %}

with revenue as (

    select
        earner_name,
        any_value(earner_ownership)                                 as attribution_ownership,
        string_agg(distinct value_chain_layer, '; ' order by value_chain_layer)
                                                                    as revenue_layers,
        string_agg(distinct flow_entity_slug, '; ' order by flow_entity_slug)
                                                                    as flow_entities,
        sum(revenue_usd_low)                                        as revenue_low_window,
        sum(revenue_usd_base)                                       as revenue_base_window,
        sum(revenue_usd_high)                                       as revenue_high_window,
        -- the weakest rating among the earner's lines
        case
            when countif(confidence_rating = 'Low') > 0 then 'Low'
            when countif(confidence_rating = 'Medium') > 0 then 'Medium'
            else 'High'
        end                                                         as confidence_rating
    from {{ ref('fct_revenue_attribution') }}
    group by earner_name

),

registry_flow as (

    select
        r.entity_name                                               as earner_name,
        sum(e.adjusted_volume_usd)                                  as flow_usd
    from {{ ref('fct_entity_stablecoin_daily') }} as e
    inner join {{ ref('entity_registry') }} as r
        on r.entity_slug = e.entity_slug
    group by 1

),

counterparty_flow as (

    select
        earner_name,
        sum(flow_usd)                                               as flow_usd
    from {{ ref('fct_counterparty_revenue_daily') }}
    group by 1

)

select
    rv.earner_name,
    p.company_name,
    p.company_type,
    coalesce(p.value_chain_role, rv.revenue_layers)                 as value_chain_role,
    rv.revenue_layers,
    p.headquarters,
    coalesce(
        p.ownership_classification,
        case rv.attribution_ownership
            when 'African' then 'African-owned'
            when 'Foreign' then 'Foreign-owned'
            when 'Decentralised' then 'Decentralized protocol'
            else 'Unknown'
        end
    )                                                               as ownership_classification,
    rv.attribution_ownership,
    -- the profile and the revenue model disagree (e.g. Aave counted as a foreign venue)
    p.ownership_classification is not null
        and not starts_with(p.ownership_classification,
            case rv.attribution_ownership
                when 'African' then 'African'
                when 'Foreign' then 'Foreign'
                when 'Decentralised' then 'Decentralized'
                else 'Unknown'
            end)                                                    as ownership_mismatch,
    p.african_presence,
    p.stablecoins_supported,
    p.networks_supported,
    rv.flow_entities,
    coalesce(rf.flow_usd, cf.flow_usd)                              as flow_with_registry_usd,
    round(safe_divide(rv.revenue_base_window, coalesce(rf.flow_usd, cf.flow_usd)) * 10000, 2)
                                                                    as implied_take_rate_bps,
    rv.revenue_low_window,
    rv.revenue_base_window,
    rv.revenue_high_window,
    rv.revenue_low_window  * 365 / {{ window_days }}                as revenue_low_annual,
    rv.revenue_base_window * 365 / {{ window_days }}                as revenue_base_annual,
    rv.revenue_high_window * 365 / {{ window_days }}                as revenue_high_annual,
    safe_divide(rv.revenue_base_window, sum(rv.revenue_base_window) over ())
                                                                    as share_of_total_base,
    p.publicly_reported_revenue_usd,
    p.reported_revenue_period,
    p.company_name is null and not ends_with(rv.earner_name, ' order-book sellers')
                                                                    as profile_missing,
    rv.confidence_rating,
    p.confidence                                                    as profile_confidence,
    p.source                                                        as profile_source,
    '{{ var("study_start_date") }}'                                 as window_start,
    '{{ var("study_end_date") }}'                                   as window_end
from revenue as rv
left join {{ ref('company_profiles') }} as p
    on p.earner_name = rv.earner_name
left join registry_flow as rf
    on rf.earner_name = rv.earner_name
left join counterparty_flow as cf
    on cf.earner_name = rv.earner_name
