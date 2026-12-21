{{ config(materialized='table') }}

/*
  Leakage view: where each entity's USDT/USDC went to, and came from, in the study window.
  One row = one entity x direction x chain x counterparty address.

  Source: Arkham top counterparties for the window (stg_arkham__counterparties_window).
  Arkham returns the largest counterparties only, so share_of_entity_flow shows how much of
  the entity's total flow (from the Arkham histogram) these rows explain.

  counterparty_region, checked in this order:
    own_wallets   the counterparty is the entity itself
    african       entity_registry says African-owned, or the Tron label seed says african
    foreign       entity_registry says foreign-owned, or the Tron label seed says foreign/global
    foreign       any other Arkham-labelled entity (assumed: these are mostly global exchanges;
                  region_basis = 'assumed_foreign_arkham_entity' so they can be reviewed)
    unlabelled    Arkham has no label for the address (customers, OTC desks, unknown firms)
*/

with cp as (

    select * from {{ ref('stg_arkham__counterparties_window') }}

),

registry as (

    select entity_slug, entity_name, ownership_classification
    from {{ ref('entity_registry') }}

),

label_regions as (

    -- one region per company name in the Tron label seed
    select
        lower(trim(entity_name))        as name_key,
        any_value(region)               as region
    from {{ ref('tron_address_labels') }}
    where region in ('african', 'foreign', 'global')
    group by 1

),

entity_totals as (

    -- total external flow per entity and direction, from the transfer histogram
    select
        entity_slug,
        sum(inflow_usd)                 as total_in_usd,
        sum(outflow_usd)                as total_out_usd
    from {{ ref('int_arkham_entity_stablecoin_daily') }}
    group by 1

),

classified as (

    select
        cp.*,
        case
            when cp.counterparty_entity_id = cp.entity_slug then 'own_wallets'
            when reg.entity_slug is not null
                then if(starts_with(lower(reg.ownership_classification), 'african'), 'african', 'foreign')
            when lr.region = 'african' then 'african'
            when lr.region in ('foreign', 'global') then 'foreign'
            when cp.counterparty_entity_id is not null then 'foreign'
            else 'unlabelled'
        end                                                 as counterparty_region,
        case
            when cp.counterparty_entity_id = cp.entity_slug then 'own_wallets'
            when reg.entity_slug is not null then 'entity_registry'
            when lr.region is not null then 'tron_label_seed'
            when cp.counterparty_entity_id is not null then 'assumed_foreign_arkham_entity'
            else 'no_label'
        end                                                 as region_basis
    from cp
    left join registry as reg
        on reg.entity_slug = cp.counterparty_entity_id
    left join label_regions as lr
        on lr.name_key = lower(trim(cp.counterparty_entity_name))

)

select
    c.entity_slug,
    r.entity_name,
    r.ownership_classification                              as entity_ownership,
    c.window_start,
    c.window_end,
    c.flow,
    c.chain,
    c.counterparty_address,
    c.counterparty_entity_id,
    c.counterparty_entity_name,
    c.counterparty_entity_type,
    c.counterparty_label,
    c.counterparty_region,
    c.region_basis,
    c.usd,
    c.transaction_count,
    safe_divide(c.usd, if(c.flow = 'in', t.total_in_usd, t.total_out_usd))
                                                            as share_of_entity_flow,
    'arkham_top_counterparties'                             as data_source,
    -- labels are Arkham's and only the top counterparties are returned
    if(c.region_basis in ('entity_registry', 'tron_label_seed', 'own_wallets'), 'Medium', 'Low')
                                                            as confidence_rating
from classified as c
left join registry as r
    on r.entity_slug = c.entity_slug
left join entity_totals as t
    on t.entity_slug = c.entity_slug
