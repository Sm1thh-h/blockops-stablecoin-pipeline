{{ config(materialized='table') }}

/*
  Entity registry at wallet level (brief: minimum data model "Entity registry").
  One row per chain and labelled address.

  Wallets come from int_wallet_labels (seeds and Arkham) and int_inferred_exchange_wallets.
  Company type, headquarters, operating regions and ownership come from entity_registry
  first, then company_profiles, then the label itself.

  region describes the company, never the person using the wallet:
    african   based in an African market, or labelled african in a seed
    foreign   based elsewhere (region_assumed = true when only Arkham names the company)
    global    protocols, bridges and issuers with no single home market
  Region and ownership are separate: Luno operates from South Africa (african) and is
  foreign-owned.
*/

with labels as (

    select
        chain, address, entity_key, entity_name, entity_type, region, region_assumed,
        address_role, label_source, confidence_rating
    from {{ ref('int_wallet_labels') }}

),

company as (

    select distinct entity_key, entity_name, entity_type, region, region_assumed
    from labels

),

wallets as (

    select * from labels

    union all

    select
        i.chain,
        i.address,
        i.entity_key,
        c.entity_name,
        c.entity_type,
        c.region,
        c.region_assumed,
        'inferred_collection_wallet'                        as address_role,
        concat('On-chain: swept from ', cast(i.deposit_addresses as string),
               ' labelled deposit addresses')               as label_source,
        'Medium'                                            as confidence_rating
    from {{ ref('int_inferred_exchange_wallets') }} as i
    inner join company as c
        on c.entity_key = i.entity_key

),

registry as (

    select
        {{ entity_key('entity_name') }}                     as entity_key,
        entity_slug,
        entity_name,
        headquarters,
        operating_regions,
        ownership_classification,
        primary_operating_country,
        case value_chain_layer
            when 'Payments' then 'payment_provider'
            when 'Stablecoin Issuer' then 'issuer'
            else 'exchange'
        end                                                 as entity_type
    from {{ ref('entity_registry') }}

),

profiles as (

    -- one profile per company; "Circle distributors" and similar rows have their own key
    select
        {{ entity_key('earner_name') }}                     as entity_key,
        any_value(headquarters)                             as headquarters,
        any_value(african_presence)                         as african_presence,
        any_value(ownership_classification)                 as ownership_classification,
        -- Arkham and Dune call most firms exchanges; the profile says what they really are
        any_value(case
            when regexp_contains(lower(company_type), r'^payment|ramp') then 'payment_provider'
            when lower(company_type) = 'custodian' then 'custodian'
            when starts_with(lower(company_type), 'defi') then 'defi'
            when regexp_contains(lower(company_type), r'gambling|market maker|prime broker|liquidity provider|lender')
                then 'other'
        end)                                                as entity_type
    from {{ ref('company_profiles') }}
    group by 1

)

select
    w.chain,
    w.address                                               as wallet_address,
    w.entity_key,
    r.entity_slug,
    coalesce(r.entity_name, w.entity_name)                  as entity_name,
    coalesce(r.entity_type, p.entity_type, w.entity_type)   as entity_type,
    w.address_role,
    coalesce(r.headquarters, p.headquarters)                as headquarters,
    coalesce(r.operating_regions, p.african_presence)       as operating_regions,
    r.primary_operating_country,
    case
        when r.entity_slug is not null then 'african'
        when coalesce(p.entity_type, w.entity_type) in ('dex_pool', 'defi', 'bridge') then 'global'
        else w.region
    end                                                     as region,
    r.entity_slug is null and w.region_assumed              as region_assumed,
    case
        when starts_with(lower(coalesce(r.ownership_classification, p.ownership_classification)), 'african') then 'African'
        when starts_with(lower(coalesce(r.ownership_classification, p.ownership_classification)), 'foreign') then 'Foreign'
        when starts_with(lower(coalesce(r.ownership_classification, p.ownership_classification)), 'decentral') then 'Decentralised'
        when w.entity_type in ('dex_pool', 'defi') then 'Decentralised'
        when w.region = 'foreign' then 'Foreign'
        else 'Unknown'
    end                                                     as ownership_classification,
    w.label_source,
    w.confidence_rating
from wallets as w
left join registry as r
    on r.entity_key = w.entity_key
left join profiles as p
    on p.entity_key = w.entity_key
