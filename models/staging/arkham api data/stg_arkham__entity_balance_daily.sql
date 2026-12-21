-- one row per entity, chain, stablecoin and day: what Arkham shows the entity holding
-- loaded by ingestion/arkham_API/pull_arkham_window_extras.py
{{ config(materialized='view') }}

with src as (
    select *
    from {{ source('raw_arkham', 'entity_balance_daily') }}
    -- dates come from vars in dbt_project.yml
    where balance_date between '{{ var("study_start_date") }}' and '{{ var("study_end_date") }}'
),

-- keep the latest pull if the same day was loaded twice
latest as (
    select *
    from src
    where true
    qualify row_number() over (
        partition by entity_slug, chain, symbol, balance_date
        order by pulled_at desc
    ) = 1
)

select
    entity_slug,
    chain,
    symbol                  as stablecoin,
    balance_date,
    balance                 as balance_native,
    balance_usd,
    price_usd,
    pulled_at,
    'arkham_portfolio_timeseries' as data_source
from latest
