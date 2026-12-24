-- Stablecoin inflow by country for the study window, with how much of it was measured on-chain.
-- Compare ranges, not only base figures: see confidence_rating.
select
    country,
    region,
    round(stablecoin_inflow_usd_low)                    as inflow_low_usd,
    round(stablecoin_inflow_usd_base)                   as inflow_base_usd,
    round(stablecoin_inflow_usd_high)                   as inflow_high_usd,
    round(safe_divide(stablecoin_inflow_usd_base, sum(stablecoin_inflow_usd_base) over ()), 3)
                                                        as share_of_seven_countries,
    round(measured_inflow_usd)                          as measured_inflow_usd,
    round(safe_divide(measured_inflow_usd, stablecoin_inflow_usd_base), 3)
                                                        as measured_share_of_base,
    confidence_rating
from {{ ref('fct_country_stablecoin_estimate') }}
order by inflow_base_usd desc
