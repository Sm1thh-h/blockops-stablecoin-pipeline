-- Stablecoins into, out of and through each country in the study window (brief: question 1).
select
    country,
    round(inflow_usd_low)                               as inflow_low_usd,
    round(inflow_usd_base)                              as inflow_base_usd,
    round(inflow_usd_high)                              as inflow_high_usd,
    round(outflow_usd_low)                              as outflow_low_usd,
    round(outflow_usd_base)                             as outflow_base_usd,
    round(outflow_usd_high)                             as outflow_high_usd,
    round(passed_through_usd_base)                      as passed_through_base_usd,
    round(net_inflow_usd_base)                          as net_inflow_base_usd,
    round(total_flow_usd_base)                          as total_flow_base_usd,
    round(safe_divide(measured_outflow_usd, outflow_usd_base), 3)
                                                        as measured_share_of_outflow
from {{ ref('fct_country_stablecoin_flows') }}
order by inflow_base_usd desc
