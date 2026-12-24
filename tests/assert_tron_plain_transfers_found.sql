-- warns when almost no tron transfer is signed by its own sender. Normal wallets sign their own
-- transfers, so this would mean the signer address and the sender address no longer compare
{{ config(severity='warn') }}

select countif(is_plain_transfer) as plain_transfers, count(*) as transfers
from {{ ref('fct_stablecoin_transfers') }}
where chain = 'tron'
having countif(is_plain_transfer) < 0.2 * count(*)
