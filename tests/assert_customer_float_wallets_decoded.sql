-- warns when a tron counterparty address could not be turned into hex, so its wallet is
-- missing from int_tron__customer_float_daily
{{ config(severity='warn') }}

select counterparty_address
from {{ ref('fct_counterparty_flows') }}
where chain = 'tron'
  and flow = 'out'
  and counterparty_region = 'unlabelled'
  and not regexp_contains(counterparty_address, r'^T[1-9A-HJ-NP-Za-km-z]{33}$')
