{{ config(materialized='table') }}

/*
  Revenue earned by other firms on the flows they have with registry entities.
  One row = one day x entity x counterparty owner x chain.

  Source: fct_counterparty_flows (Arkham top counterparties for the study window).
  Arkham gives one total per counterparty for the whole window, so each total is spread
  evenly over the days in the window.

  Revenue = flow x conversion x rate, with one row of the counterparty_fee_assumptions seed
  per role and direction (direction is from the registry entity's side):
    issuer           Circle. in = mint (USDC received from Circle), out = redemption.
    payment_provider owners whose company_profiles value_chain_role starts with Payments
                     (BVNK, RedotPay, Coinsbuy, ...), both directions.
    exchange_venue   any other named owner (Bybit, Bitfinex, Binance, Luno, ...), both
                     directions. Conversion is the share of transfers that become a trade
                     on that exchange.
  Own wallets, unlabelled addresses and generic labels are left out: no owner, no earner.

  This line is small next to the flows: it is the fee those venues earn, not the value of
  the liquidity. The flow shares are in report_counterparty_owners.
*/

with flows as (

    select
        c.entity_slug,
        c.entity_name,
        c.window_start,
        c.window_end,
        c.flow,
        c.chain,
        c.counterparty_owner_id,
        c.counterparty_owner_name,
        c.counterparty_region,
        c.region_basis,
        c.usd,
        case
            when c.counterparty_owner_id = 'circle' then 'issuer'
            when starts_with(p.value_chain_role, 'Payments') then 'payment_provider'
            else 'exchange_venue'
        end                                                                 as counterparty_role
    from {{ ref('fct_counterparty_flows') }} as c
    left join {{ ref('company_profiles') }} as p
        on p.earner_name = c.counterparty_owner_name
    where c.counterparty_region in ('african', 'foreign')

),

priced as (

    select
        f.*,
        a.assumption_id,
        case a.counterparty_role
            when 'issuer' then 'Stablecoin Issuer'
            when 'payment_provider' then 'Payments'
            else 'Liquidity / other exchanges'
        end                                                                 as value_chain_layer,
        a.revenue_line,
        a.confidence,
        f.usd * a.conversion_low  * a.rate_low_bps  / 10000                as revenue_low,
        f.usd * a.conversion_base * a.rate_base_bps / 10000                as revenue_base,
        f.usd * a.conversion_high * a.rate_high_bps / 10000                as revenue_high
    from flows as f
    inner join {{ ref('counterparty_fee_assumptions') }} as a
        on  a.counterparty_role = f.counterparty_role
        and a.flow_direction in (f.flow, 'both')

),

by_owner as (

    select
        entity_slug,
        window_start,
        window_end,
        chain,
        value_chain_layer,
        revenue_line,
        counterparty_owner_id,
        min(counterparty_owner_name)                                        as counterparty_owner_name,
        any_value(counterparty_region)                                      as counterparty_region,
        any_value(region_basis)                                             as region_basis,
        any_value(confidence)                                               as confidence,
        sum(usd)                                                            as flow_usd,
        sum(revenue_low)                                                    as revenue_low,
        sum(revenue_base)                                                   as revenue_base,
        sum(revenue_high)                                                   as revenue_high
    from priced
    group by entity_slug, window_start, window_end, chain, value_chain_layer, revenue_line,
             counterparty_owner_id

),

days as (

    select
        b.*,
        d                                                                   as activity_date,
        date_diff(b.window_end, b.window_start, day) + 1                    as window_days
    from by_owner as b
    cross join unnest(generate_date_array(b.window_start, b.window_end)) as d

)

select
    activity_date,
    value_chain_layer,
    revenue_line,
    counterparty_owner_name                                                 as earner_name,
    if(counterparty_region = 'african', 'African', 'Foreign')               as earner_ownership,
    counterparty_owner_id,
    region_basis,
    entity_slug                                                             as flow_entity_slug,
    chain,
    'USDT+USDC'                                                             as stablecoin,
    flow_usd / window_days                                                  as flow_usd,
    revenue_low / window_days                                               as revenue_usd_low,
    revenue_base / window_days                                              as revenue_usd_base,
    revenue_high / window_days                                              as revenue_usd_high,
    -- owners found only by Arkham labels or deposit tags stay Low
    if(confidence = 'Medium' and region_basis in ('entity_registry', 'tron_label_seed'),
       'Medium', 'Low')                                                     as confidence_rating,
    'arkham_top_counterparties'                                             as data_source
from days
