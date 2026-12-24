{{ config(materialized='table') }}

-- Estimated stablecoin inflow per country for the study window. One row per country.
--
-- estimate = crypto received in the benchmark year
--            x stablecoin share
--            x days in the study window / days in the benchmark year
--            x activity factor (study window against an average month)
--
-- measured_inflow_usd is what the labelled company wallets received on-chain. It is part of
-- the estimate, so never add the two together.
-- These are money received, not revenue, and not in + out like adjusted_volume_usd.
with benchmarks as (

    select
        *,
        (date_diff(date '{{ var("study_end_date") }}', date '{{ var("study_start_date") }}', day) + 1)
            / (date_diff(benchmark_end, benchmark_start, day) + 1)
                                                        as window_share_of_year
    from {{ ref('country_activity_benchmarks') }}

),

measured as (

    -- a company counts in its main country, so foreign customers of VALR sit in South Africa
    select
        country,
        sum(exchange_inflow_usd)                        as measured_inflow_usd,
        count(distinct entity_slug)                     as measured_companies
    from {{ ref('fct_entity_stablecoin_daily') }}
    where exchange_inflow_usd > 0
    group by 1

)

select
    b.country,
    b.country_code,
    b.region,
    date '{{ var("study_start_date") }}'                as period_start,
    date '{{ var("study_end_date") }}'                  as period_end,

    b.crypto_received_usd_low * b.stablecoin_share_low
        * b.window_share_of_year * b.activity_factor_low
                                                        as stablecoin_inflow_usd_low,
    b.crypto_received_usd_base * b.stablecoin_share_base
        * b.window_share_of_year * b.activity_factor_base
                                                        as stablecoin_inflow_usd_base,
    b.crypto_received_usd_high * b.stablecoin_share_high
        * b.window_share_of_year * b.activity_factor_high
                                                        as stablecoin_inflow_usd_high,

    -- NULL means no labelled company in that country, not zero activity
    m.measured_inflow_usd,
    coalesce(m.measured_companies, 0)                   as measured_companies,

    b.crypto_received_basis,
    b.stablecoin_share_basis,
    b.activity_factor_basis,
    'published_benchmark_estimate'                      as data_source,
    b.confidence                                        as confidence_rating,
    b.source_urls
from benchmarks as b
left join measured as m
    on m.country = b.country
