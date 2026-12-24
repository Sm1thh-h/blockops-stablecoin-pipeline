{{ config(
    materialized='table',
    partition_by={'field': 'block_date', 'data_type': 'date'},
    cluster_by=['flow_entity_slug', 'chain']
) }}

/*
  Revenue attribution per transfer (brief: minimum data model "Revenue attribution table").
  One row per transfer x registry company it touches. A transfer between two registry
  companies has a row for each.

  This is an economic allocation, not a list of fees charged on each transfer. Each day's
  revenue for a company in fct_revenue_attribution is spread over that company's outside
  transfers of the day, in proportion to their size. Only the network fee is measured per
  transfer.

  Use fct_revenue_attribution for totals. The totals here are lower, because revenue of a
  company with no transfers in the fact table on a day (Quidax, Binance, or a chain other than
  tron and ethereum) has nothing to be spread over. tests/assert_transfer_revenue_not_over_allocated.sql
  checks that nothing is counted twice.

  Estimates are the base case; total_revenue_estimate_low and _high carry the range.
*/

with sides as (

    select sender_entity_slug as flow_entity_slug, *
    from {{ ref('fct_stablecoin_transfers') }}
    where sender_entity_slug is not null
      and transfer_classification != 'internal_transfer'
      and amount_usd > 0

    union all

    select receiver_entity_slug as flow_entity_slug, *
    from {{ ref('fct_stablecoin_transfers') }}
    where receiver_entity_slug is not null
      and transfer_classification != 'internal_transfer'
      and amount_usd > 0

),

weighted as (

    select
        *,
        amount_usd / sum(amount_usd) over (partition by flow_entity_slug, block_date)
                                                                        as day_share,
        count(*) over (partition by chain, transaction_hash, log_index)  as registry_sides
    from sides

),

daily_revenue as (

    -- network fees are left out here because the fact table has the measured fee
    select
        flow_entity_slug,
        activity_date,
        sum(if(value_chain_layer = 'Stablecoin Issuer', revenue_usd_base, 0))           as issuer,
        sum(if(value_chain_layer = 'Exchange', revenue_usd_base, 0))                    as exchange,
        sum(if(value_chain_layer = 'FX / off-ramp', revenue_usd_base, 0))               as fx,
        sum(if(value_chain_layer = 'Payments', revenue_usd_base, 0))                    as payments,
        sum(if(value_chain_layer = 'Liquidity / other exchanges', revenue_usd_base, 0)) as liquidity,
        sum(if(value_chain_layer = 'Wallet & custody', revenue_usd_base, 0))            as custody,
        sum(if(value_chain_layer = 'Infrastructure', revenue_usd_base, 0))              as infrastructure,
        sum(if(value_chain_layer = 'Compliance', revenue_usd_base, 0))                  as compliance,
        sum(if(earner_ownership = 'African', revenue_usd_base, 0))                      as african,
        sum(if(earner_ownership = 'Foreign', revenue_usd_base, 0))                      as offshore,
        sum(if(earner_ownership not in ('African', 'Foreign'), revenue_usd_base, 0))    as unknown,
        sum(revenue_usd_low)                                                            as total_low,
        sum(revenue_usd_base)                                                           as total_base,
        sum(revenue_usd_high)                                                           as total_high
    from {{ ref('fct_revenue_attribution') }}
    where value_chain_layer != 'Network'
    group by 1, 2

)

select
    w.block_date,
    w.block_timestamp,
    w.chain,
    w.transaction_hash,
    w.log_index,
    w.stablecoin,
    w.flow_entity_slug,
    w.transfer_classification,
    w.amount_usd,
    w.day_share,
    r.issuer         * w.day_share                          as issuer_income_estimate,
    -- shared when both sides are registry companies, so the fee is counted once
    w.network_fee_usd / w.registry_sides                    as network_fee,
    r.exchange       * w.day_share                          as exchange_fee_estimate,
    r.fx             * w.day_share                          as fx_spread_estimate,
    r.payments       * w.day_share                          as payment_processing_fee_estimate,
    r.liquidity      * w.day_share                          as liquidity_fee_estimate,
    r.custody        * w.day_share                          as wallet_or_custody_fee_estimate,
    r.infrastructure * w.day_share                          as infrastructure_fee_estimate,
    r.compliance     * w.day_share                          as compliance_fee_estimate,
    r.african        * w.day_share                          as african_revenue_estimate,
    r.offshore       * w.day_share                          as offshore_revenue_estimate,
    r.unknown        * w.day_share                          as unknown_owner_revenue_estimate,
    r.total_low      * w.day_share                          as total_revenue_estimate_low,
    r.total_base     * w.day_share                          as total_revenue_estimate_base,
    r.total_high     * w.day_share                          as total_revenue_estimate_high,
    '{{ var("assumption_version", "v1") }}'                 as assumption_version,
    'Low'                                                   as confidence_rating
from weighted as w
inner join daily_revenue as r
    on  r.flow_entity_slug = w.flow_entity_slug
    and r.activity_date = w.block_date
