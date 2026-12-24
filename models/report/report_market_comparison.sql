-- Africa next to Latin America and Southeast Asia, year to June 2026.
-- One row per country, plus one total row per market group.
-- Estimated stablecoins received = crypto received x stablecoin share. Money received, not revenue.
-- These are yearly figures: do not compare them with the November figures.
with markets as (

    select
        m.market_group,
        m.country,
        m.gdp_usd_2025,
        m.population_2025,
        m.conversion_cost_bps,
        m.local_exchange_share,
        coalesce(b.crypto_received_usd_base, m.crypto_received_usd)     as crypto_usd,
        coalesce(b.crypto_received_usd_low * b.stablecoin_share_low,
                 m.crypto_received_usd * m.stablecoin_share_low)        as stablecoin_usd_low,
        coalesce(b.crypto_received_usd_base * b.stablecoin_share_base,
                 m.crypto_received_usd * m.stablecoin_share_base)       as stablecoin_usd_base,
        coalesce(b.crypto_received_usd_high * b.stablecoin_share_high,
                 m.crypto_received_usd * m.stablecoin_share_high)       as stablecoin_usd_high,
        coalesce(b.confidence, m.confidence)                            as confidence_rating
    from {{ ref('comparison_markets') }} as m
    left join {{ ref('country_activity_benchmarks') }} as b
        on b.country = m.country

),

all_rows as (

    select
        market_group, 'country' as row_type, country as market,
        crypto_usd, stablecoin_usd_low, stablecoin_usd_base, stablecoin_usd_high,
        gdp_usd_2025, population_2025, conversion_cost_bps, local_exchange_share, confidence_rating
    from markets

    union all

    -- the cost is weighted by stablecoins received, over countries that have a published cost
    select
        market_group, 'group', concat(market_group, ' (', cast(count(*) as string), ' countries)'),
        sum(crypto_usd), sum(stablecoin_usd_low), sum(stablecoin_usd_base), sum(stablecoin_usd_high),
        sum(gdp_usd_2025), sum(population_2025),
        safe_divide(sum(conversion_cost_bps * stablecoin_usd_base),
                    sum(if(conversion_cost_bps is not null, stablecoin_usd_base, null))),
        null, 'Low'
    from markets
    group by market_group

)

select
    market_group,
    row_type,
    market,
    round(crypto_usd)                                                   as crypto_received_usd,
    round(stablecoin_usd_low)                                           as stablecoin_received_low_usd,
    round(stablecoin_usd_base)                                          as stablecoin_received_base_usd,
    round(stablecoin_usd_high)                                          as stablecoin_received_high_usd,
    round(safe_divide(stablecoin_usd_base, gdp_usd_2025), 4)            as stablecoin_share_of_gdp,
    round(safe_divide(crypto_usd, gdp_usd_2025), 4)                     as crypto_share_of_gdp,
    round(safe_divide(stablecoin_usd_base, population_2025), 1)         as stablecoin_usd_per_person,
    round(conversion_cost_bps, 1)                                       as conversion_cost_bps,
    local_exchange_share,
    confidence_rating
from all_rows
order by row_type desc, market_group, stablecoin_received_base_usd desc
