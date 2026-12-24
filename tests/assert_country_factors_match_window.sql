-- The activity factors are for one window. Fails when the study window changes without new factors.
select country, activity_factor_start, activity_factor_end
from {{ ref('country_activity_benchmarks') }}
where activity_factor_start != date '{{ var("study_start_date") }}'
   or activity_factor_end != date '{{ var("study_end_date") }}'
