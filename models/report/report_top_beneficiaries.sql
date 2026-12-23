-- Top 20 earners from African stablecoin activity in the study window (brief: table of the
-- top 20 beneficiaries). Ranked on base revenue; annual figures are a one-month run-rate.
with ranked_companies as (

    select
        row_number() over (
            order by revenue_base_window desc
        ) as rank,

        coalesce(company_name, earner_name) as company,
        ownership_classification,
        headquarters,
        revenue_layers as value_chain_layer,

        round(revenue_low_window) as revenue_low,
        round(revenue_base_window) as revenue_base,
        round(revenue_high_window) as revenue_high,
        round(revenue_base_annual) as revenue_base_annual,

        round(share_of_total_base, 3) as share_of_total_base,
        round(flow_with_registry_usd) as flow_with_registry_usd,

        implied_take_rate_bps,
        confidence_rating

    from {{ ref('fct_company_revenue') }}

    where revenue_high_window > 0

)

select *
from ranked_companies
where rank <= 20
order by rank
