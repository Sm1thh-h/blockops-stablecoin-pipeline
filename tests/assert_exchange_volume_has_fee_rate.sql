-- warns when measured volume for a registry entity has no trading fee rate,
-- because that volume drops out of fct_daily_revenue without any error
{{ config(severity='warn') }}

select v.entity_slug, v.pair, v.stablecoin, sum(v.volume_usd) as volume_usd
from {{ ref('stg_exchange__daily_volume') }} as v
inner join {{ ref('entity_registry') }} as r
    using (entity_slug)
left join {{ ref('revenue_assumptions') }} as a
    on  a.entity_slug = v.entity_slug
    and a.stablecoin  = v.stablecoin
    and a.fee_type in ('trading_fee_maker', 'trading_fee_taker', 'trading_fee_taker_stable_to_stable')
where a.entity_slug is null
  and v.volume_usd > 0
group by 1, 2, 3