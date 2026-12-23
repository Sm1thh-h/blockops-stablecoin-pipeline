-- one row per entity and counterparty address: USDT/USDC sent or received during the window
-- loaded by ingestion/arkham_API/pull_arkham_window_extras.py
{{ config(materialized='view') }}

with src as (
    select *
    from {{ source('raw_arkham', 'entity_counterparties_window') }}
    where window_start = '{{ var("study_start_date") }}'
      and window_end   = '{{ var("study_end_date") }}'
),

latest as (
    select *
    from src
    where true
    qualify row_number() over (
        partition by entity_slug, query_flow, chain, counterparty_address
        order by pulled_at desc
    ) = 1
)

select
    entity_slug,
    window_start,
    window_end,
    query_flow                              as flow,
    chain,
    counterparty_address,
    counterparty_entity_id,
    counterparty_entity_name,
    counterparty_entity_type,
    counterparty_label,
    counterparty_deposit_service,
    counterparty_is_user_address,
    counterparty_entity_id is not null      as counterparty_is_labelled,
    usd,
    transaction_count,
    pulled_at,
    'arkham_counterparties' as data_source
from latest
