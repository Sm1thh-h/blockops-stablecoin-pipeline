{{ config(materialized='table') }}

-- Estimated stablecoins going into, out of and through each country in the study window.
--
-- outflow = measured outflow of labelled companies (VALR, Luno)
--           + unmeasured inflow x outflow ratio
-- passed_through = the smaller of inflow and outflow: money that came in and was matched by
--           money that left in the same window.
-- net_inflow = inflow - outflow. It is small next to the error in both, so read the sign with care.
-- Inflow and outflow cover all receipts and sends in the country, domestic ones too, so they are
-- not cross-border flows alone.
with inflow as (

    select * from {{ ref('fct_country_stablecoin_estimate') }}

),

measured as (

    select
        country,
        sum(exchange_outflow_usd)                       as measured_outflow_usd
    from {{ ref('fct_entity_stablecoin_daily') }}
    where exchange_outflow_usd > 0
    group by 1

),

ratios as (

    -- a country's own row wins over the 'all' row
    select
        i.country,
        coalesce(own.outflow_ratio_low, fallback.outflow_ratio_low)        as ratio_low,
        coalesce(own.outflow_ratio_base, fallback.outflow_ratio_base)      as ratio_base,
        coalesce(own.outflow_ratio_high, fallback.outflow_ratio_high)      as ratio_high,
        coalesce(own.confidence, fallback.confidence)                      as ratio_confidence
    from inflow as i
    left join {{ ref('country_outflow_assumptions') }} as own
        on own.country = i.country
    left join {{ ref('country_outflow_assumptions') }} as fallback
        on fallback.country = 'all'

),

flows as (

    select
        i.country,
        i.region,
        i.period_start,
        i.period_end,
        i.stablecoin_inflow_usd_low                     as inflow_usd_low,
        i.stablecoin_inflow_usd_base                    as inflow_usd_base,
        i.stablecoin_inflow_usd_high                    as inflow_usd_high,
        {% for c in ['low', 'base', 'high'] %}
        coalesce(m.measured_outflow_usd, 0)
            + greatest(i.stablecoin_inflow_usd_{{ c }} - coalesce(i.measured_inflow_usd, 0), 0)
              * r.ratio_{{ c }}                         as outflow_usd_{{ c }},
        {% endfor %}
        i.measured_inflow_usd,
        m.measured_outflow_usd,
        r.ratio_confidence
    from inflow as i
    inner join ratios as r
        on r.country = i.country
    left join measured as m
        on m.country = i.country

)

select
    *,
    least(inflow_usd_base, outflow_usd_base)            as passed_through_usd_base,
    inflow_usd_base - outflow_usd_base                  as net_inflow_usd_base,
    inflow_usd_base + outflow_usd_base                  as total_flow_usd_base
from flows
