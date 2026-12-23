{{ config(
    materialized='table',
    sql_header="""
create temp function tron_base58_to_hex(s string)
returns string
language js as r'''
  if (s === null || s === undefined) return null;
  var A = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  var bytes = [0];
  for (var i = 0; i < s.length; i++) {
    var v = A.indexOf(s[i]);
    if (v < 0) return null;
    var carry = v;
    for (var j = 0; j < bytes.length; j++) {
      carry += bytes[j] * 58;
      bytes[j] = carry & 0xff;
      carry >>= 8;
    }
    while (carry > 0) { bytes.push(carry & 0xff); carry >>= 8; }
  }
  for (var k = 0; k < s.length && s[k] === '1'; k++) bytes.push(0);
  bytes.reverse();
  if (bytes.length !== 25) return null;
  var out = '';
  for (var m = 0; m < 21; m++) out += ('0' + bytes[m].toString(16)).slice(-2);
  return out;
''';
"""
) }}

/*
  Stablecoins held on tron by the outside wallets that registry exchanges paid out to.
  One row = one exchange x stablecoin x day.

  Wallets: the unlabelled tron addresses an exchange sent USDT/USDC to in the window
  (fct_counterparty_flows, Arkham top counterparties). They are mostly the exchange's
  customers or businesses it pays; the location of each wallet is not known, only that it
  is paid by an African exchange.

  Balance: raw_tron only covers the study window, so the opening balance is unknown. For
  each wallet the running net flow (received minus sent) is taken from the first day, and
  the lowest opening balance consistent with it is added (the amount needed so the
  balance never goes below zero). The result is a floor on what the wallet held.

  Arkham returns the top counterparties only (48 tron wallets for VALR in Nov 2026), so
  this is a floor on customer float as well.
*/

with wallets as (

    select distinct
        entity_slug,
        tron_base58_to_hex(counterparty_address)            as address_hex
    from {{ ref('fct_counterparty_flows') }}
    where chain = 'tron'
      and flow = 'out'
      and counterparty_region = 'unlabelled'
      and tron_base58_to_hex(counterparty_address) is not null

),

transfers as (

    -- received
    select
        date(t.block_timestamp)                             as activity_date,
        t.stablecoin,
        w.entity_slug,
        w.address_hex,
        t.amount_native                                     as net_native
    from {{ ref('stg_tron__stablecoin_transfers') }} as t
    inner join wallets as w
        on w.address_hex = t.receiver_address_hex

    union all

    -- sent
    select
        date(t.block_timestamp)                             as activity_date,
        t.stablecoin,
        w.entity_slug,
        w.address_hex,
        -t.amount_native                                    as net_native
    from {{ ref('stg_tron__stablecoin_transfers') }} as t
    inner join wallets as w
        on w.address_hex = t.sender_address_hex

),

days as (

    select d as activity_date
    from unnest(generate_date_array(
        date('{{ var("study_start_date") }}'), date('{{ var("study_end_date") }}'))) as d

),

wallet_days as (

    -- every wallet x coin x day, so a quiet day keeps the previous balance
    select
        k.entity_slug,
        k.address_hex,
        k.stablecoin,
        d.activity_date,
        coalesce(sum(t.net_native), 0)                      as net_native
    from (select distinct entity_slug, address_hex, stablecoin from transfers) as k
    cross join days as d
    left join transfers as t
        on  t.address_hex = k.address_hex
        and t.stablecoin = k.stablecoin
        and t.activity_date = d.activity_date
    group by 1, 2, 3, 4

),

running as (

    select
        *,
        sum(net_native) over (
            partition by entity_slug, address_hex, stablecoin
            order by activity_date
        )                                                   as running_net
    from wallet_days

),

floored as (

    select
        *,
        running_net - least(0, min(running_net) over (
            partition by entity_slug, address_hex, stablecoin
        ))                                                  as balance_floor
    from running

)

select
    entity_slug,
    stablecoin,
    activity_date,
    count(distinct address_hex)                             as wallets,
    -- USDT and USDC are priced at $1
    sum(balance_floor)                                      as float_usd,
    'tron_running_net_flow_floor'                           as balance_basis
from floored
group by 1, 2, 3
