{{ config(materialized='table') }}

/*
  Daily totals of fct_stablecoin_transfers. Small, so reports read this and not the fact table.
  One row per day x chain x stablecoin x transfer_classification x adjustment_reason x
  size band x African company involved.

  use_case maps the type of transfer to the categories in the brief (question 2):
    Exchange trading            deposits, withdrawals and moves between exchanges. This is money
                                going to and from exchanges; the trades happen off-chain.
    Payment company flows       cross-border, B2B and remittance payments together. The chain
                                does not show which of the three a transfer is.
    Treasury activity           coins issued and redeemed
    DeFi activity               known DEX pools and lending protocols
    Unlabelled contract calls   swaps, batch payouts and relayed payments with no known company
    Unlabelled wallets          plain transfers between unknown wallets. P2P transfers are in
                                here, together with business payments and unlabelled services.
    Internal movements, Bridges, Other institutions
  usd columns are raw. For adjusted volume filter on is_adjusted_volume.
*/

select
    block_date,
    chain,
    stablecoin,
    issuer,
    transfer_classification,
    case
        when transfer_classification in ('exchange_deposit', 'exchange_withdrawal', 'exchange_to_exchange')
            then 'Exchange trading'
        when transfer_classification = 'payment_provider_flow' then 'Payment company flows'
        when transfer_classification in ('issuer_mint', 'issuer_redemption') then 'Treasury activity'
        when transfer_classification = 'defi' then 'DeFi activity'
        when transfer_classification = 'internal_transfer' then 'Internal movements'
        when transfer_classification = 'bridge' then 'Bridges'
        when transfer_classification = 'other_labelled' then 'Other institutions'
        when transfer_classification = 'unattributed_contract' then 'Unlabelled contract calls'
        when transfer_classification = 'unattributed_wallet' then 'Unlabelled wallets'
    end                                                     as use_case,
    is_adjusted_volume,
    coalesce(adjustment_reason, 'none')                     as adjustment_reason,
    case
        when amount_usd < 250 then '1. under $250'
        when amount_usd < 10000 then '2. $250 to $10k'
        when amount_usd < 1000000 then '3. $10k to $1m'
        else '4. $1m and over'
    end                                                     as size_band,
    -- the African company in the transfer; 'none' when there is no labelled one
    case
        when sender_region = 'african' and receiver_region = 'african' and sender_entity != receiver_entity
            then concat(least(sender_entity, receiver_entity), ' and ', greatest(sender_entity, receiver_entity))
        when sender_region = 'african' then sender_entity
        when receiver_region = 'african' then receiver_entity
        else 'none'
    end                                                     as african_entity,
    count(*)                                                as transfer_count,
    sum(amount_usd)                                         as volume_usd,
    sum(network_fee_usd)                                    as network_fees_usd,
    countif(has_fee_row)                                    as transfers_with_fee
from {{ ref('fct_stablecoin_transfers') }}
group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
