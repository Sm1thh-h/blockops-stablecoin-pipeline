{{ config(materialized='table') }}

/*
  Revenue map: every revenue line from every layer in one table.
  One row = one day x layer x revenue line x earner x entity whose flow produced it x chain x coin.

  Layers and sources:
    Exchange            fct_daily_revenue (trading and withdrawal fees)
    Stablecoin Issuer   fct_issuer_revenue_daily (reserve income on balances held)
    Network             fct_entity_stablecoin_daily (Tron transfer fees only)
    FX / off-ramp       fct_fx_premium_daily (premium over the reference rate)

  earner_ownership is normalised to African, Foreign, Decentralised or Unknown.
  flow_entity_slug is the entity in entity_registry whose activity produced the revenue
  (for issuer rows, the entity holding the coins). Sum revenue_usd_* for totals.
*/

with exchange as (

    select
        activity_date,
        'Exchange'                                  as value_chain_layer,
        revenue_line,
        entity_name                                 as earner_name,
        case
            when starts_with(lower(ownership_classification), 'african') then 'African'
            when starts_with(lower(ownership_classification), 'foreign') then 'Foreign'
            else 'Unknown'
        end                                         as earner_ownership,
        entity_slug                                 as flow_entity_slug,
        chain,
        stablecoin,
        revenue_usd_low,
        revenue_usd_base,
        revenue_usd_high,
        confidence_rating,
        'fct_daily_revenue'                         as source_model
    from {{ ref('fct_daily_revenue') }}

),

issuer as (

    select
        activity_date,
        value_chain_layer,
        revenue_line,
        earner_name,
        case
            when earner_ownership in ('Foreign', 'African') then earner_ownership
            else 'Unknown'
        end                                         as earner_ownership,
        holding_entity_slug                         as flow_entity_slug,
        chain,
        stablecoin,
        revenue_usd_low,
        revenue_usd_base,
        revenue_usd_high,
        confidence_rating,
        'fct_issuer_revenue_daily'                  as source_model
    from {{ ref('fct_issuer_revenue_daily') }}

),

network as (

    -- low prices every transfer at $0.50 (rented energy, take-rate sheet N1);
    -- base and high are the measured average fee, itself an upper bound
    select
        period_covered                              as activity_date,
        'Network'                                   as value_chain_layer,
        'tron_transfer_fees'                        as revenue_line,
        'Tron network (TRX burned / validators)'    as earner_name,
        'Decentralised'                             as earner_ownership,
        entity_slug                                 as flow_entity_slug,
        blockchain_network                          as chain,
        stablecoin,
        least(raw_transaction_count * 0.5, network_fees_usd)
                                                    as revenue_usd_low,
        network_fees_usd                            as revenue_usd_base,
        network_fees_usd                            as revenue_usd_high,
        'Low'                                       as confidence_rating,
        'fct_entity_stablecoin_daily'               as source_model
    from {{ ref('fct_entity_stablecoin_daily') }}
    where network_fees_usd is not null

),

fx as (

    select
        activity_date,
        value_chain_layer,
        revenue_line,
        earner_name,
        earner_ownership,
        exchange_slug                               as flow_entity_slug,
        'not_applicable'                            as chain,
        stablecoin,
        revenue_usd_low,
        revenue_usd_base,
        revenue_usd_high,
        confidence_rating,
        'fct_fx_premium_daily'                      as source_model
    from {{ ref('fct_fx_premium_daily') }}

)

select * from exchange
union all
select * from issuer
union all
select * from network
union all
select * from fx
