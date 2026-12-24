{{ config(materialized='table') }}

-- Estimated use of the stablecoins received in each country. One row = country x use case.
--
-- Shares come from use_case_assumptions. What is left is exchange and DeFi use: trading,
-- investment and exchange liquidity.
-- Labelled exchanges already received a measured part of the inflow, so the other uses cannot be
-- more than the rest. Where they are (South Africa), they are scaled down in proportion.
-- low and high are the range of the share, on the base inflow. They do not add up across use cases.
-- On-chain data cannot show intent: these are published shares, not measurements.
with inflow as (

    select
        country,
        stablecoin_inflow_usd_base                      as inflow_usd,
        least(coalesce(measured_inflow_usd, 0) / stablecoin_inflow_usd_base, 1)
                                                        as measured_exchange_share
    from {{ ref('fct_country_stablecoin_estimate') }}

),

ranked as (

    -- a country's own row wins over the 'all' row
    select
        i.country,
        i.inflow_usd,
        i.measured_exchange_share,
        a.use_case,
        a.share_low, a.share_base, a.share_high,
        row_number() over (
            partition by i.country, a.use_case
            order by if(a.country = i.country, 0, 1)
        )                                               as choice
    from inflow as i
    inner join {{ ref('use_case_assumptions') }} as a
        on a.country in (i.country, 'all')

),

scaled as (

    select
        *,
        least(1, (1 - measured_exchange_share) / sum(share_base) over (partition by country))
                                                        as scale_factor
    from ranked
    where choice = 1

),

named as (

    select
        country,
        inflow_usd,
        measured_exchange_share,
        use_case,
        share_low * scale_factor                        as share_low,
        share_base * scale_factor                       as share_base,
        least(share_high * scale_factor, 1 - measured_exchange_share)
                                                        as share_high,
        scale_factor
    from scaled

),

remainder as (

    select
        country,
        any_value(inflow_usd)                           as inflow_usd,
        any_value(measured_exchange_share)              as measured_exchange_share,
        'exchange_and_defi'                             as use_case,
        greatest(1 - sum(share_high), any_value(measured_exchange_share))
                                                        as share_low,
        1 - sum(share_base)                             as share_base,
        1 - sum(share_low)                              as share_high,
        any_value(scale_factor)                         as scale_factor
    from named
    group by country

),

combined as (

    select * from named
    union all
    select * from remainder

)

select
    country,
    use_case,
    share_low,
    share_base,
    share_high,
    inflow_usd * share_low                              as usd_low,
    inflow_usd * share_base                             as usd_base,
    inflow_usd * share_high                             as usd_high,
    scale_factor < 1                                    as scaled_to_measured_exchange_flow,
    if(country = 'Egypt', 'Very low', 'Low')            as confidence_rating
from combined
