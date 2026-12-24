-- warns when an entity has daily balances for some but not all days of the window,
-- which usually means the Arkham time series stopped early or the load was partial
{{ config(severity='warn') }}

select
    entity_slug,
    count(distinct balance_date) as days_with_balance,
    date_diff(date '{{ var("study_end_date") }}', date '{{ var("study_start_date") }}', day) + 1 as days_in_window
from {{ ref('stg_arkham__entity_balance_daily') }}
group by 1
having count(distinct balance_date)
     < date_diff(date '{{ var("study_end_date") }}', date '{{ var("study_start_date") }}', day) + 1
