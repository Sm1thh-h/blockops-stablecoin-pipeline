-- fails if the yield seed was set for a different window than the one in dbt_project.yml,
-- because T-bill yields change month to month
select *
from {{ ref('issuer_yield_assumptions') }}
where window_start != date '{{ var("study_start_date") }}'
   or window_end   != date '{{ var("study_end_date") }}'
