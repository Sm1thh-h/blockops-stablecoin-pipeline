-- one row per currency and day: official-style reference rate against the US dollar
{{ config(materialized='view') }}

with src as (
    select *
    from {{ source('raw_exchange_market', 'fx_reference_daily') }}
    where rate_date between '{{ var("study_start_date") }}' and '{{ var("study_end_date") }}'
),

latest as (
    select *
    from src
    where true
    qualify row_number() over (partition by currency, rate_date order by pulled_at desc) = 1
)

select
    rate_date,
    upper(currency)         as currency,
    units_per_usd,
    usd_per_unit,
    source,
    source_url,
    pulled_at
from latest
