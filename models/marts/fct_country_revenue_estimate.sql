{{ config(materialized='table') }}

/*
  Estimated revenue on the stablecoin inflow that is NOT measured, for the seven countries.
  One row = one country x layer x revenue line x earner, for the whole study window.

  Nothing here overlaps fct_revenue_attribution:
    - inflow already received by labelled companies (VALR, Luno) is taken off first
    - order-book volume of companies counted from a volume estimate (Quidax) is taken off
      the converted volume
  Small exception: the FX premium on Binance USDT/ZAR (about $25m of volume) can be in both.

  Revenue lines, on the unmeasured inflow:
    trading_fees       converted volume x trading fee
    conversion_spread  converted volume x (conversion cost - trading fee) x income share
    reserve_income     inflow per day x days held x reserve yield (Tether and Circle)
    transfer_fees      inflow x network fee
    payment_fees       inflow x payment share x processing fee
  Rates are in the country_revenue_assumptions and issuer_yield_assumptions seeds.
  Who earns the trading fee and the conversion spread comes from revenue_owner_shares
  (owner_view = 'supported'). The foreign part of the fee is split between named platforms by
  their P2P activity, a one-day reading, where p2p_platform_activity has the country.
  Local P2P traders are individuals, so they are kept apart from African companies.
  Wallet, infrastructure and compliance fees are left out: they are charged per company, and
  the number of companies in each country is not known.

  low, base and high each use the matching inflow case and rates, so low and high are extremes.
*/

{% set cases = ['low', 'base', 'high'] %}

with inflow as (

    {% for c in cases %}
    select
        country,
        '{{ c }}'                                           as scenario,
        date_diff(period_end, period_start, day) + 1        as window_days,
        greatest(stablecoin_inflow_usd_{{ c }} - coalesce(measured_inflow_usd, 0), 0)
                                                            as unmeasured_inflow_usd
    from {{ ref('fct_country_stablecoin_estimate') }}
    {% if not loop.last %}union all{% endif %}
    {% endfor %}

),

assumptions as (

    {% for c in cases %}
    select assumption_id, country, '{{ c }}' as scenario, value_{{ c }} as assumption_value
    from {{ ref('country_revenue_assumptions') }}
    {% if not loop.last %}union all{% endif %}
    {% endfor %}

),

-- a country's own row wins over the 'all' row
picked as (

    select
        i.country,
        i.scenario,
        a.assumption_id,
        coalesce(
            max(if(a.country = i.country, a.assumption_value, null)),
            max(if(a.country = 'all', a.assumption_value, null))
        )                                                   as assumption_value
    from inflow as i
    inner join assumptions as a
        on  a.scenario = i.scenario
        and a.country in (i.country, 'all')
    group by 1, 2, 3

),

rates as (

    select
        country,
        scenario
        {% for a in ['converted_share', 'trading_fee_bps', 'fx_income_share', 'conversion_cost_bps',
                     'holding_days', 'usdt_share', 'network_fee_bps', 'payment_share',
                     'payment_fee_bps'] %}
        , max(if(assumption_id = '{{ a }}', assumption_value, null)) as {{ a }}
        {% endfor %}
    from picked
    group by 1, 2

),

yields as (

    {% for c in cases %}
    select
        '{{ c }}'                                           as scenario,
        max(if(stablecoin = 'USDT' and metric = 'reserve_yield', rate_{{ c }}, null))
                                                            as usdt_yield,
        max(if(stablecoin = 'USDC' and metric = 'reserve_yield', rate_{{ c }}, null))
                                                            as usdc_yield,
        -- one split for all cases, so low, base and high stay in order for each earner
        max(if(stablecoin = 'USDC' and metric = 'distributor_share', rate_base, null))
                                                            as usdc_distributor_share
    from {{ ref('issuer_yield_assumptions') }}
    {% if not loop.last %}union all{% endif %}
    {% endfor %}

),

-- volume already in the revenue map for companies without a measured on-chain inflow
volume_proxies as (

    {% for c in cases %}
    select
        r.primary_operating_country                         as country,
        '{{ c }}'                                           as scenario,
        sum(v.volume_usd_{{ c }})                           as proxy_volume_usd
    from {{ ref('exchange_volume_estimates') }} as v
    inner join {{ ref('entity_registry') }} as r
        on r.entity_slug = v.entity_slug
    where v.entity_slug not in (
        select entity_slug
        from {{ ref('fct_entity_stablecoin_daily') }}
        where exchange_inflow_usd > 0
    )
    group by 1, 2
    {% if not loop.last %}union all{% endif %}
    {% endfor %}

),

owners as (

    select
        country,
        max(if(value_chain_layer = 'Exchange', african_share, 0))           as fee_african,
        max(if(value_chain_layer = 'Exchange', foreign_share, 0))           as fee_foreign,
        max(if(value_chain_layer = 'FX / off-ramp', african_share, 0))      as fx_african,
        max(if(value_chain_layer = 'FX / off-ramp', foreign_share, 0))      as fx_foreign,
        max(if(value_chain_layer = 'FX / off-ramp', local_trader_share, 0)) as fx_trader
    from {{ ref('revenue_owner_shares') }}
    where owner_view = 'supported'
    group by 1

),

platforms as (

    select
        country,
        platform,
        activity_24h / sum(activity_24h) over (partition by country)        as platform_share
    from {{ ref('p2p_platform_activity') }}

),

base as (

    select
        i.*,
        o.* except (country),
        r.* except (country, scenario),
        y.* except (scenario),
        greatest(
            i.unmeasured_inflow_usd * r.converted_share - coalesce(p.proxy_volume_usd, 0), 0
        )                                                   as converted_usd,
        i.unmeasured_inflow_usd / i.window_days * r.holding_days
                                                            as balance_usd
    from inflow as i
    inner join rates as r
        on  r.country = i.country
        and r.scenario = i.scenario
    inner join yields as y
        on y.scenario = i.scenario
    inner join owners as o
        on o.country = i.country
    left join volume_proxies as p
        on  p.country = i.country
        and p.scenario = i.scenario

),

priced as (

    select
        *,
        converted_usd * greatest(conversion_cost_bps - trading_fee_bps, 0) / 10000 * fx_income_share
                                                            as spread_usd
    from base

),

lines as (

    select
        country, scenario,
        'Exchange'                                          as value_chain_layer,
        'trading_fees'                                      as revenue_line,
        concat('African exchanges in ', country, ' (estimate)')
                                                            as earner_name,
        'African'                                           as earner_ownership,
        converted_usd * trading_fee_bps / 10000 * fee_african
                                                            as revenue_usd
    from priced

    union all
    select
        b.country, b.scenario, 'Exchange', 'trading_fees',
        coalesce(p.platform, concat('Foreign exchanges in ', b.country, ' (estimate)')), 'Foreign',
        b.converted_usd * b.trading_fee_bps / 10000 * b.fee_foreign * coalesce(p.platform_share, 1)
    from priced as b
    left join platforms as p
        on p.country = b.country

    union all
    select
        country, scenario, 'Exchange', 'trading_fees',
        concat('Exchanges and P2P platforms in ', country, ' (estimate)'), 'Unknown',
        converted_usd * trading_fee_bps / 10000 * (1 - fee_african - fee_foreign)
    from priced

    union all
    select
        country, scenario, 'FX / off-ramp', 'conversion_spread',
        concat('Local P2P traders in ', country, ' (estimate)'), 'Local P2P traders',
        spread_usd * fx_trader
    from priced

    union all
    select
        country, scenario, 'FX / off-ramp', 'conversion_spread',
        concat('African exchanges in ', country, ' (estimate)'), 'African',
        spread_usd * fx_african
    from priced

    union all
    select
        country, scenario, 'FX / off-ramp', 'conversion_spread',
        concat('Offshore liquidity providers in ', country, ' (estimate)'), 'Foreign',
        spread_usd * fx_foreign
    from priced

    union all
    select
        country, scenario, 'FX / off-ramp', 'conversion_spread',
        concat('Off-ramps, OTC desks and P2P traders in ', country, ' (estimate)'), 'Unknown',
        spread_usd * (1 - fx_african - fx_foreign - fx_trader)
    from priced

    union all
    select
        country, scenario, 'Stablecoin Issuer', 'reserve_income', 'Tether', 'Foreign',
        balance_usd * usdt_share * usdt_yield * window_days / 365
    from priced

    union all
    select
        country, scenario, 'Stablecoin Issuer', 'reserve_income', 'Circle', 'Foreign',
        balance_usd * (1 - usdt_share) * usdc_yield * window_days / 365
            * (1 - usdc_distributor_share)
    from priced

    union all
    select
        country, scenario, 'Stablecoin Issuer', 'reserve_income', 'Circle distributors', 'Foreign',
        balance_usd * (1 - usdt_share) * usdc_yield * window_days / 365
            * usdc_distributor_share
    from priced

    union all
    select
        country, scenario, 'Network', 'transfer_fees', 'Blockchain networks (estimate)', 'Decentralised',
        unmeasured_inflow_usd * network_fee_bps / 10000
    from priced

    union all
    select
        country, scenario, 'Payments', 'payment_fees',
        concat('Payment companies in ', country, ' (estimate)'), 'Unknown',
        unmeasured_inflow_usd * payment_share * payment_fee_bps / 10000
    from priced

)

select
    country,
    date '{{ var("study_start_date") }}'                    as period_start,
    date '{{ var("study_end_date") }}'                      as period_end,
    value_chain_layer,
    revenue_line,
    earner_name,
    earner_ownership,
    sum(if(scenario = 'low', revenue_usd, 0))               as revenue_usd_low,
    sum(if(scenario = 'base', revenue_usd, 0))              as revenue_usd_base,
    sum(if(scenario = 'high', revenue_usd, 0))              as revenue_usd_high,
    'Low'                                                   as confidence_rating,
    'country_estimate'                                      as revenue_basis
from lines
group by country, value_chain_layer, revenue_line, earner_name, earner_ownership
having sum(if(scenario = 'high', revenue_usd, 0)) > 0.01
