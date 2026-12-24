-- fails if any day in the study window has no TRX price, since tron fees would come out NULL
with days as (
    select day
    from unnest(generate_date_array(
        date '{{ var("study_start_date") }}', date '{{ var("study_end_date") }}'
    )) as day
)

select d.day
from days as d
left join {{ ref('token_price_daily') }} as p
    on p.price_date = d.day and p.token = 'TRX'
where p.price_date is null
