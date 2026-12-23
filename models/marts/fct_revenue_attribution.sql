{{ config(materialized='table') }}

/*
  Revenue map: every revenue line from every layer in one table.
  One row = one day x layer x revenue line x earner x entity whose flow produced it x chain x coin.

  Layers and sources:
    Exchange            fct_daily_revenue (trading and withdrawal fees)
    Stablecoin Issuer   fct_issuer_revenue_daily (reserve income on balances held) and
                        fct_customer_float_revenue_daily (reserve income on coins held in
                        the outside tron wallets exchanges pay out to)
    Network             fct_entity_stablecoin_daily (Tron and Ethereum transfer fees)
    FX / off-ramp       fct_fx_premium_daily (premium over the reference rate)
    Liquidity / other exchanges, Payments, and issuer redemption fees
                        fct_counterparty_revenue_daily (fees other firms earn on the
                        entity's flows with them)
    Wallet & custody, Infrastructure, Compliance
                        fct_service_layer_revenue_daily (assumed rates on volume and
                        balances; earners not attributed)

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

    -- tron low prices every transfer at $0.50 (rented energy, take-rate sheet N1);
    -- ethereum low is half the measured fee (exchanges batch withdrawals);
    -- base and high are the measured average fee, itself an upper bound
    select
        period_covered                              as activity_date,
        'Network'                                   as value_chain_layer,
        concat(blockchain_network, '_transfer_fees')
                                                    as revenue_line,
        case blockchain_network
            when 'tron' then 'Tron network (TRX burned / validators)'
            when 'ethereum' then 'Ethereum network (ETH burned / validators)'
            else concat(blockchain_network, ' network')
        end                                         as earner_name,
        'Decentralised'                             as earner_ownership,
        entity_slug                                 as flow_entity_slug,
        blockchain_network                          as chain,
        stablecoin,
        if(blockchain_network = 'tron',
           least(raw_transaction_count * 0.5, network_fees_usd),
           network_fees_usd * 0.5)                  as revenue_usd_low,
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

),

counterparty as (

    select
        activity_date,
        value_chain_layer,
        revenue_line,
        earner_name,
        earner_ownership,
        flow_entity_slug,
        chain,
        stablecoin,
        revenue_usd_low,
        revenue_usd_base,
        revenue_usd_high,
        confidence_rating,
        'fct_counterparty_revenue_daily'            as source_model
    from {{ ref('fct_counterparty_revenue_daily') }}

),

service as (

    select
        activity_date,
        value_chain_layer,
        revenue_line,
        earner_name,
        earner_ownership,
        flow_entity_slug,
        chain,
        stablecoin,
        revenue_usd_low,
        revenue_usd_base,
        revenue_usd_high,
        confidence_rating,
        'fct_service_layer_revenue_daily'           as source_model
    from {{ ref('fct_service_layer_revenue_daily') }}

)

select * from exchange
union all
select * from issuer
union all
select * from network
union all
select * from fx
union all
select * from counterparty
union all
select * from service
union all
select
    activity_date,
    value_chain_layer,
    revenue_line,
    earner_name,
    case
        when earner_ownership in ('Foreign', 'African') then earner_ownership
        else 'Unknown'
    end                                             as earner_ownership,
    flow_entity_slug,
    chain,
    stablecoin,
    revenue_usd_low,
    revenue_usd_base,
    revenue_usd_high,
    confidence_rating,
    'fct_customer_float_revenue_daily'              as source_model
from {{ ref('fct_customer_float_revenue_daily') }}
