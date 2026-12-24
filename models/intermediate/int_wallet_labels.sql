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
  Known owners of tron and ethereum addresses. One row per chain and address.

  Sources, best first when two of them label the same address:
    1. label seeds (tron_address_labels, evm_address_labels)
    2. Arkham entity on a counterparty address
    3. Arkham deposit service: a customer deposit address that belongs to an exchange
    4. a label of the form "<Exchange> Deposit"
  Wallets worked out from on-chain behaviour are added later, in dim_entity_wallets.
*/

with seeds as (

    select
        'tron'                                              as chain,
        lower(address_hex)                                  as address,
        entity_name,
        entity_type,
        region,
        'wallet'                                            as address_role,
        label_source,
        initcap(confidence)                                 as confidence_rating,
        1                                                   as source_rank
    from {{ ref('tron_address_labels') }}

    union all

    select
        'ethereum',
        lower(address),
        entity_name,
        entity_type,
        region,
        'wallet',
        label_source,
        initcap(confidence),
        1
    from {{ ref('evm_address_labels') }}

),

arkham as (

    select
        chain,
        if(chain = 'tron', tron_base58_to_hex(counterparty_address), lower(counterparty_address))
                                                            as address,
        coalesce(
            counterparty_entity_name,
            regexp_extract(counterparty_label, r'^(.+) Deposit$'),
            counterparty_deposit_service
        )                                                   as entity_name,
        case
            when counterparty_entity_type is null then 'exchange'      -- deposit services
            when counterparty_entity_type in ('cex', 'otc') then 'exchange'
            when counterparty_entity_type = 'custodian' then 'custodian'
            when counterparty_entity_type = 'stablecoin' then 'issuer'
            when counterparty_entity_type = 'bridge' then 'bridge'
            when counterparty_entity_type in ('dex', 'dex-aggregator') then 'dex_pool'
            when counterparty_entity_type in ('lending-decentralized', 'yield') then 'defi'
            else 'other'
        end                                                 as entity_type,
        cast(null as string)                                as region,
        if(counterparty_entity_id is null, 'deposit_address', 'wallet')
                                                            as address_role,
        case
            when counterparty_entity_id is not null then 'Arkham entity'
            when counterparty_deposit_service is not null then 'Arkham deposit service'
            else 'Arkham deposit label'
        end                                                 as label_source,
        'Medium'                                            as confidence_rating,
        case
            when counterparty_entity_id is not null then 2
            when counterparty_deposit_service is not null then 3
            else 4
        end                                                 as source_rank
    from {{ ref('stg_arkham__counterparties_window') }}
    where chain in ('tron', 'ethereum')
      and (counterparty_entity_id is not null
           or counterparty_deposit_service is not null
           or regexp_contains(counterparty_label, r' Deposit$'))

),

all_labels as (

    select * from seeds
    union all
    select * from arkham
    where address is not null

),

-- the entity type and region of a company come from its best label anywhere, so a deposit
-- address of a payment company or issuer is not typed as an exchange
company as (

    select
        {{ entity_key('entity_name') }}                     as entity_key,
        array_agg(entity_type order by source_rank, entity_type limit 1)[offset(0)]
                                                            as entity_type,
        array_agg(entity_name order by source_rank, entity_name limit 1)[offset(0)]
                                                            as entity_name,
        max(region)                                         as region
    from all_labels
    group by 1

),

best_label as (

    select
        *,
        {{ entity_key('entity_name') }}                     as entity_key
    from all_labels
    where true
    qualify row_number() over (
        partition by chain, address
        order by source_rank, entity_name
    ) = 1

)

select
    b.chain,
    b.address,
    b.entity_key,
    c.entity_name,
    c.entity_type,
    -- companies only Arkham knows have no region in the seeds; they are assumed foreign,
    -- as in fct_counterparty_flows. The entity registry overrides this in dim_entity_wallets.
    coalesce(c.region, 'foreign')                           as region,
    c.region is null                                        as region_assumed,
    b.address_role,
    b.label_source,
    b.confidence_rating
from best_label as b
inner join company as c
    on c.entity_key = b.entity_key
