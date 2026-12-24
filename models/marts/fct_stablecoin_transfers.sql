{{ config(
    materialized='table',
    partition_by={'field': 'block_date', 'data_type': 'date'},
    cluster_by=['chain', 'transfer_classification', 'sender_entity', 'receiver_entity']
) }}

/*
  Stablecoin transfer fact table (brief: minimum data model).
  One row per USDT/USDC transfer event on tron and ethereum in the study window:
  chain + transaction_hash + log_index.

  Size: about 2.4 million tron transfers a day, so a month is a large table. Always filter on
  block_date, or read fct_transfer_daily. Set transfer_scope to 'labelled' in dbt_project.yml
  to keep only transfers with a known company on at least one side.

  transfer_classification, first match wins:
    internal_transfer         both sides belong to the same company, or an issuer moving coins
                              it has just minted or is about to burn
    bridge                    one side is a bridge, or coins minted/burned by a bridge contract
    issuer_mint               coins leaving the issuer (or the zero address) to an outside wallet
    issuer_redemption         coins sent back to the issuer or burned
    payment_provider_flow     one side is a payment company
    defi                      one side is a DEX pool or lending protocol
    exchange_to_exchange      two different exchanges
    exchange_deposit          into an exchange from anyone else
    exchange_withdrawal       out of an exchange to anyone else
    other_labelled            a known company of another kind (custodian, broker, gambling site)
    unattributed_wallet       no known company; the sender signed a plain token transfer
    unattributed_contract     no known company; the transfer happened inside a contract call
                              (swap, batch payout, relayed payment)
  This is the type of transfer, not its purpose. A transfer is not a payment, and an
  unattributed wallet says nothing about where its owner is.

  An unlabelled deposit address makes one customer deposit show up twice: customer to deposit
  address (unattributed_wallet), then the sweep into the exchange (exchange_deposit).

  is_adjusted_volume is false for the reason in adjustment_reason:
    internal, mint_or_redemption, bridge    not economic activity between two parties
    self_transfer, dust                     same address on both sides, or below
                                            adjusted_min_transfer_usd (address-poisoning spam)
    routing_leg                             a transaction with several senders keeps only its
                                            largest transfer; the others are the same money
                                            passing through. Batch payouts (one sender) keep
                                            every transfer.
    high_frequency_sender                   an unlabelled sender at or above both
                                            adjusted_max_sender_* limits: bots, market makers
                                            and services nobody has labelled
  These are the project's own rules, in the spirit of Visa's and Allium's adjusted volume but
  not the same method, so compare totals with theirs before quoting them side by side.
  They are also stricter than adjusted_volume_usd in fct_entity_stablecoin_daily, which only
  removes internal moves.

  network_fee_usd is the transaction fee split evenly over its stablecoin transfers. On tron it
  is an upper bound, because senders who stake or rent energy pay less.
*/

{% set scope = var('transfer_scope', 'all') %}
{% if scope not in ('all', 'labelled') %}
  {{ exceptions.raise_compiler_error("transfer_scope must be 'all' or 'labelled', got: " ~ scope) }}
{% endif %}

with transfers as (

    select
        *,
        count(*) over (partition by chain, transaction_hash)            as transfers_in_tx,
        min(sender_address) over (partition by chain, transaction_hash)
            != max(sender_address) over (partition by chain, transaction_hash)
                                                                        as tx_has_several_senders,
        row_number() over (
            partition by chain, transaction_hash
            order by amount_native desc, log_index
        )                                                               as size_rank_in_tx
    from {{ ref('int_stablecoin_transfers') }}

),

senders as (

    select
        chain,
        sender_address,
        count(*)                                                        as window_transfers,
        sum(amount_native)                                              as window_usd
    from {{ ref('int_stablecoin_transfers') }}
    group by 1, 2
    having count(*) >= {{ var('adjusted_max_sender_transfers', 1000) }}
       and sum(amount_native) >= {{ var('adjusted_max_sender_volume_usd', 10000000) }}

),

wallets as (

    select
        chain, wallet_address, entity_key, entity_slug, entity_name, entity_type, region,
        ownership_classification, confidence_rating
    from {{ ref('dim_entity_wallets') }}

),

fees as (

    select
        'tron'                                                          as chain,
        transaction_hash,
        lower(from_address)                                             as tx_signer,
        cast(null as string)                                            as tx_called_contract,
        'TRX'                                                           as fee_token,
        cast(fee_trx as float64)                                        as fee_native
    from {{ ref('stg_tron__tx_fees') }}

    union all

    select
        'ethereum',
        transaction_hash,
        lower(tx_sender),
        lower(tx_called_contract),
        'ETH',
        cast(fee_eth as float64)
    from {{ ref('stg_eth__transaction') }}

),

prices as (

    select price_date, token, usd_price
    from {{ ref('token_price_daily') }}

),

joined as (

    select
        t.*,
        s.entity_key                                                    as sender_key,
        s.entity_slug                                                   as sender_entity_slug,
        s.entity_name                                                   as sender_entity,
        s.entity_type                                                   as sender_entity_type,
        s.region                                                        as sender_region,
        s.ownership_classification                                      as sender_ownership,
        s.confidence_rating                                             as sender_label_confidence,
        r.entity_key                                                    as receiver_key,
        r.entity_slug                                                   as receiver_entity_slug,
        r.entity_name                                                   as receiver_entity,
        r.entity_type                                                   as receiver_entity_type,
        r.region                                                        as receiver_region,
        r.ownership_classification                                      as receiver_ownership,
        r.confidence_rating                                             as receiver_label_confidence,
        f.transaction_hash is not null                                  as has_fee_row,
        f.fee_native / t.transfers_in_tx                                as network_fee_native,
        f.fee_native / t.transfers_in_tx * p.usd_price                  as network_fee_usd,
        -- compare the last 40 characters: tron logs and receipts prefix addresses differently
        coalesce(
            t.transfers_in_tx = 1
            and right(f.tx_signer, 40) = right(t.sender_address, 40)
            and (t.chain = 'tron' or f.tx_called_contract = t.token_contract),
            false)                                                      as is_plain_transfer,
        coalesce(c.entity_type = 'bridge', false)                       as called_bridge,
        h.sender_address is not null                                    as sender_is_high_frequency
    from transfers as t
    left join fees as f
        on  f.chain = t.chain
        and f.transaction_hash = t.transaction_hash
    left join prices as p
        on  p.token = f.fee_token
        and p.price_date = t.block_date
    left join wallets as s
        on  s.chain = t.chain
        and s.wallet_address = t.sender_address
    left join wallets as r
        on  r.chain = t.chain
        and r.wallet_address = t.receiver_address
    left join wallets as c
        on  c.chain = t.chain
        and c.wallet_address = f.tx_called_contract
    left join senders as h
        on  h.chain = t.chain
        and h.sender_address = t.sender_address
    {% if scope == 'labelled' %}
    where s.wallet_address is not null
       or r.wallet_address is not null
    {% endif %}

),

classified as (

    select
        *,
        case
            when sender_key = receiver_key then 'internal_transfer'
            when sender_entity_type in ('issuer', 'mint_burn')
             and receiver_entity_type in ('issuer', 'mint_burn') then 'internal_transfer'
            when sender_entity_type = 'bridge' or receiver_entity_type = 'bridge' then 'bridge'
            when called_bridge
             and (sender_entity_type = 'mint_burn' or receiver_entity_type = 'mint_burn') then 'bridge'
            when sender_entity_type in ('issuer', 'mint_burn') then 'issuer_mint'
            when receiver_entity_type in ('issuer', 'mint_burn') then 'issuer_redemption'
            when sender_entity_type = 'payment_provider'
              or receiver_entity_type = 'payment_provider' then 'payment_provider_flow'
            when sender_entity_type in ('dex_pool', 'defi')
              or receiver_entity_type in ('dex_pool', 'defi') then 'defi'
            when sender_entity_type = 'exchange' and receiver_entity_type = 'exchange'
                then 'exchange_to_exchange'
            when receiver_entity_type = 'exchange' then 'exchange_deposit'
            when sender_entity_type = 'exchange' then 'exchange_withdrawal'
            when sender_key is not null or receiver_key is not null then 'other_labelled'
            when is_plain_transfer then 'unattributed_wallet'
            else 'unattributed_contract'
        end                                                             as transfer_classification
    from joined

),

adjusted as (

    select
        *,
        case
            when transfer_classification = 'internal_transfer' then 'internal'
            when transfer_classification in ('issuer_mint', 'issuer_redemption') then 'mint_or_redemption'
            when transfer_classification = 'bridge' then 'bridge'
            when sender_address = receiver_address then 'self_transfer'
            when amount_native < {{ var('adjusted_min_transfer_usd', 0.01) }} then 'dust'
            when tx_has_several_senders and size_rank_in_tx > 1 then 'routing_leg'
            when sender_is_high_frequency and sender_key is null then 'high_frequency_sender'
        end                                                             as adjustment_reason
    from classified

)

select
    block_timestamp,
    block_date,
    chain,
    transaction_hash,
    log_index,
    token_contract,
    stablecoin,
    issuer,
    sender_address,
    receiver_address,
    sender_entity_slug,
    receiver_entity_slug,
    sender_entity,
    receiver_entity,
    sender_entity_type,
    receiver_entity_type,
    coalesce(sender_region, 'unattributed')                             as sender_region,
    coalesce(receiver_region, 'unattributed')                           as receiver_region,
    sender_ownership,
    receiver_ownership,
    amount_native,
    amount_native                                                       as amount_usd,  -- USDT and USDC counted at 1 USD
    network_fee_native,
    network_fee_usd,
    has_fee_row,
    transfers_in_tx,
    is_plain_transfer,
    transfer_classification,
    adjustment_reason is null                                           as is_adjusted_volume,
    adjustment_reason,
    coalesce(sender_region = 'african', false)
        or coalesce(receiver_region = 'african', false)                 as touches_african_entity,
    -- the weaker of the two labels; Low when neither side is known
    case
        when sender_key is null and receiver_key is null then 'Low'
        when 'Low' in (coalesce(sender_label_confidence, 'High'), coalesce(receiver_label_confidence, 'High')) then 'Low'
        when 'Medium' in (coalesce(sender_label_confidence, 'High'), coalesce(receiver_label_confidence, 'High')) then 'Medium'
        else 'High'
    end                                                                 as confidence_rating,
    data_source
from adjusted
