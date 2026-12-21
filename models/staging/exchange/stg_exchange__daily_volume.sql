-- one row per exchange, stablecoin pair and day, from the exchange APIs
{{ config(materialized='view') }}

with src as (
    select *
    from {{ source('raw_exchange_market', 'exchange_daily_volume') }}
    -- coingecko rows are whole-exchange volume (all pairs), not stablecoin volume
    where source = 'exchange_api'
      and pair_type in ('stable_to_fiat', 'stable_to_stable')
      -- dates come from vars in dbt_project.yml
      and activity_date between '{{ var("study_start_date") }}' and '{{ var("study_end_date") }}'
),

-- loads before 21 Dec appended without deleting, so keep the latest pull per pair and day
latest as (
    select *
    from src
    where true
    qualify row_number() over (
        partition by exchange, pair, activity_date
        order by pulled_at desc
    ) = 1
)

select
    lower(exchange)                                              as entity_slug,
    upper(pair)                                                  as pair,
    base,
    quote,
    -- the fee seed calls USDT/USDC swaps 'USDT-USDC'
    if(pair_type = 'stable_to_stable', 'USDT-USDC', stablecoin)  as stablecoin,
    fiat,
    pair_type,
    activity_date,
    stablecoin_volume,
    volume_usd,
    trade_count,
    close_price,
    volume_method,
    pulled_at,
    'exchange_api'                                               as data_source
from latest
 