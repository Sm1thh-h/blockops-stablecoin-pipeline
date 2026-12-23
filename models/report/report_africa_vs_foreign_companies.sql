-- How many earners, and how much revenue, by ownership (brief questions 6 and 7).
-- Read it by revenue: company counts depend on which counterparties Arkham has labelled.
select
    ownership_classification,
    count(*)                                                        as companies,
    -- earners with at least 1% of total base revenue; the long tail of small venues
    -- comes from the Arkham counterparty list and says little on its own
    countif(share_of_total_base >= 0.01)                            as material_companies,
    round(sum(revenue_low_window))                                  as revenue_low,
    round(sum(revenue_base_window))                                 as revenue_base,
    round(sum(revenue_high_window))                                 as revenue_high,
    round(sum(share_of_total_base), 3)                              as share_of_total_base
from {{ ref('fct_company_revenue') }}
where revenue_high_window > 0
group by 1
order by revenue_base desc

