-- warns when an earner in the revenue table has no row in company_profiles
{{ config(severity='warn') }}

select earner_name, revenue_base_window
from {{ ref('fct_company_revenue') }}
where profile_missing
