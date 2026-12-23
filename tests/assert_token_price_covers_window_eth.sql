-- fails if token_price_daily is missing an ETH price for any day of the study window
with days as (
    select d as price_date
    from unnest(generate_date_array(
        date('{{ var("study_start_date") }}'), date('{{ var("study_end_date") }}'))) as d
)

select days.price_date
from days
left join {{ ref('token_price_daily') }} as p
    on p.price_date = days.price_date and p.token = 'ETH'
where p.price_date is null