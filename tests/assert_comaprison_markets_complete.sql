-- Every African country in the comparison must exist in country_activity_benchmarks, and the
-- other way round, otherwise the Africa total is wrong.
select
    m.country as comparison_country,
    b.country as benchmark_country
from (select country from {{ ref('comparison_markets') }} where market_group = 'Africa') as m
full outer join {{ ref('country_activity_benchmarks') }} as b
    on b.country = m.country
where m.country is null
   or b.country is null
