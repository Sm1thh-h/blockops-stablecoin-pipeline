-- The brief asks for seven countries.
select count(*) as countries
from {{ ref('fct_country_stablecoin_estimate') }}
having count(*) != 7
