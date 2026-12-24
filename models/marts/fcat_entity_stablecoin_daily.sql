{{ config(materialized='table') }}

/*
  Deliverable 1: stablecoin market dataset.
  Grain: one row per entity x blockchain network x stablecoin x day.

  Source: int_arkham_entity_stablecoin_daily (Arkham histogram, labelled wallets only).
  Volumes are therefore a floor: wallets Arkham has not labelled are not in them.

  Active wallets and bridge flows come from the transfer fact table, for tron and ethereum
  only. NULL means "not measured", never zero.

  network_fees_usd is filled for tron and ethereum: every on-chain transfer in the row (in,
  out and internal) x the average fee per stablecoin transfer on that chain that day.
  Upper bound: tron wallets that stake TRX for energy pay less, and exchanges batch
  ethereum withdrawals. Other chains stay NULL.

  Threshold for the large-transfer flag can be changed per run:
    dbt run -s fct_entity_stablecoin_daily --vars '{large_transfer_threshold_usd: 500000}'
*/

with daily as (

    select * from {{ ref('int_arkham_entity_stablecoin_daily') }}

),

entities as (

    -- Geography comes only from the entity registry (verified institution), never from wallets.
    select
        entity_slug,
        entity_name,
        value_chain_layer           as primary_layer,
        ownership_classification,
        primary_operating_country   as country
    from {{ ref('entity_registry') }}

),

issuers as (

    -- Join on symbol, canonical token only: bridged and wrapped versions point to an
    -- underlying token and are excluded here so each symbol matches exactly one issuer.
    select
        symbol                      as stablecoin,
        issuer
    from {{ ref('stablecoin_registry') }}
    where nullif(trim(underlying_token_id), '') is null
      and lower(cast(include_in_stablecoin_total as string)) = 'true'

),

-- counted from single transfers, tron and ethereum only
transfer_level as (

    select
        entity_slug, chain, stablecoin, activity_date,
        active_sending_wallets, active_receiving_wallets, bridge_flow_usd
    from {{ ref('int_entity_transfer_daily') }}

),

chain_fees as (

    select 'tron' as chain, block_date, stablecoin, avg_fee_usd_per_transfer
    from {{ ref('int_tron__daily_fee_per_transfer') }}
    union all
    select 'ethereum' as chain, block_date, stablecoin, avg_fee_usd_per_transfer
    from {{ ref('int_eth__daily_fee_per_transfer') }}

),

balances as (

    -- end-of-day USDT/USDC held in the entity's labelled wallets (Arkham portfolio time series)
    select
        entity_slug,
        chain,
        stablecoin,
        balance_date,
        sum(balance_usd)                                as balance_usd
    from {{ ref('stg_arkham__entity_balance_daily') }}
    group by 1, 2, 3, 4

),

measured as (

    select
        d.entity_slug,
        d.chain                                         as blockchain_network,
        d.chain_family,
        d.stablecoin,
        d.activity_date,

        -- Raw = everything Arkham reports, including moves between the entity's own wallets.
        d.gross_volume_usd                              as raw_volume_usd,
        d.inflow_count + d.outflow_count + d.internal_count
                                                        as raw_transaction_count,

        -- Adjusted = internal moves removed. This is the only adjustment applied.
        d.external_volume_usd                           as adjusted_volume_usd,
        d.inflow_count + d.outflow_count                as adjusted_transaction_count,

        d.inflow_usd,
        d.outflow_usd,
        d.internal_usd,
        d.internal_exceeds_inflow,
        d.data_source

    from daily as d

),

final as (

    select
        -- who and where
        e.country,
        case
            when e.country in ('Nigeria', 'South Africa', 'Kenya', 'Ghana', 'Uganda', 'Tanzania')
                then 'Sub-Saharan Africa'
            when e.country = 'Egypt' then 'North Africa'
            else 'Unmapped'
        end                                             as region,
        'entity_registry.primary_operating_country'     as country_basis,
        m.entity_slug,
        e.entity_name,
        e.ownership_classification,

        -- what moved and on which rails
        m.stablecoin,
        i.issuer,
        m.blockchain_network,
        m.chain_family,

        -- period
        m.activity_date                                 as period_covered,
        'day'                                           as period_grain,

        -- volume and counts
        m.raw_transaction_count,
        m.adjusted_transaction_count,
        m.raw_volume_usd,
        m.adjusted_volume_usd,
        'internal_transfers_removed_only'               as volume_adjustment_method,
        safe_divide(m.adjusted_volume_usd, m.adjusted_transaction_count)
                                                        as average_transaction_size_usd,

        -- flows. Exchange flows only for entities whose primary layer is Exchange,
        -- payment-provider flows only for primary layer Payments.
        if(e.primary_layer = 'Exchange', m.inflow_usd, null)
                                                        as exchange_inflow_usd,
        if(e.primary_layer = 'Exchange', m.outflow_usd, null)
                                                        as exchange_outflow_usd,
        if(e.primary_layer = 'Payments', m.inflow_usd + m.outflow_usd, null)
                                                        as payment_provider_flow_usd,

        -- from the transfer fact table: outside wallets that sent to / received from the entity
        -- that day. NULL on other chains and where the fact table has no transfer for the
        -- entity. Wallets, not people, and daily counts cannot be added up over days.
        tl.active_sending_wallets,
        tl.active_receiving_wallets,
        b.balance_usd                                   as stablecoin_balances_usd,
        tl.bridge_flow_usd,
        m.raw_transaction_count * cf.avg_fee_usd_per_transfer
                                                        as network_fees_usd,

        -- review flags
        m.internal_exceeds_inflow,
        safe_divide(m.adjusted_volume_usd, m.adjusted_transaction_count)
            > {{ var('large_transfer_threshold_usd', 1000000) }}
                                                        as large_transfer_profile,

        -- provenance and confidence
        m.data_source,
        'labelled_wallets_only_floor'                   as volume_basis,
        case
            when m.internal_exceeds_inflow then 'Low'
            when safe_divide(m.adjusted_volume_usd, m.adjusted_transaction_count)
                 > {{ var('large_transfer_threshold_usd', 1000000) }} then 'Low'
            else 'Medium'
        end                                             as confidence_rating,
        case
            when m.internal_exceeds_inflow
                then 'Internal movement exceeds inflow on this day; direction labelling may be unreliable.'
            when safe_divide(m.adjusted_volume_usd, m.adjusted_transaction_count)
                 > {{ var('large_transfer_threshold_usd', 1000000) }}
                then 'Average transfer is very large; likely treasury or liquidity movement. Check on an explorer.'
            else 'Arkham-labelled wallets only; deposit sweeps may be counted twice, so external volume is an upper bound on customer activity.'
        end                                             as confidence_reason

    from measured as m
    left join entities as e
        on e.entity_slug = m.entity_slug
    left join issuers as i
        on i.stablecoin = m.stablecoin
    left join balances as b
        on  b.entity_slug = m.entity_slug
        and b.chain = m.blockchain_network
        and b.stablecoin = m.stablecoin
        and b.balance_date = m.activity_date
    left join transfer_level as tl
        on  tl.entity_slug = m.entity_slug
        and tl.chain = m.blockchain_network
        and tl.stablecoin = m.stablecoin
        and tl.activity_date = m.activity_date
    left join chain_fees as cf
        on  cf.chain = m.blockchain_network
        and cf.block_date = m.activity_date
        and cf.stablecoin = m.stablecoin

)

select * from final