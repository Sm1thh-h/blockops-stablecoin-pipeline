-- How much of each registry company's activity the transfer fact table sees, next to Arkham.
-- coverage near 1 means the wallet labels are good. Well below 1 means wallets are missing;
-- well above 1 means deposits are counted that Arkham treats as internal sweeps (customer
-- deposit addresses that nobody has labelled as the company's own).
with facts as (

    select
        entity_slug, chain, stablecoin,
        sum(inflow_usd)                                     as fact_inflow_usd,
        sum(outflow_usd)                                    as fact_outflow_usd,
        sum(inflow_count)                                   as fact_inflow_count,
        sum(outflow_count)                                  as fact_outflow_count
    from {{ ref('int_entity_transfer_daily') }}
    group by 1, 2, 3

),

arkham as (

    select
        entity_slug, chain, stablecoin,
        sum(inflow_usd)                                     as arkham_inflow_usd,
        sum(outflow_usd)                                    as arkham_outflow_usd,
        sum(inflow_count)                                   as arkham_inflow_count,
        sum(outflow_count)                                  as arkham_outflow_count
    from {{ ref('int_arkham_entity_stablecoin_daily') }}
    where chain in ('tron', 'ethereum')
    group by 1, 2, 3

)

select
    coalesce(a.entity_slug, f.entity_slug)                  as entity_slug,
    coalesce(a.chain, f.chain)                              as chain,
    coalesce(a.stablecoin, f.stablecoin)                    as stablecoin,
    round(a.arkham_inflow_usd)                              as arkham_inflow_usd,
    round(f.fact_inflow_usd)                                as fact_inflow_usd,
    round(safe_divide(f.fact_inflow_usd, a.arkham_inflow_usd), 2)
                                                            as inflow_coverage,
    round(a.arkham_outflow_usd)                             as arkham_outflow_usd,
    round(f.fact_outflow_usd)                               as fact_outflow_usd,
    round(safe_divide(f.fact_outflow_usd, a.arkham_outflow_usd), 2)
                                                            as outflow_coverage,
    a.arkham_inflow_count,
    f.fact_inflow_count,
    a.arkham_outflow_count,
    f.fact_outflow_count
from arkham as a
full outer join facts as f
    on  f.entity_slug = a.entity_slug
    and f.chain = a.chain
    and f.stablecoin = a.stablecoin
where coalesce(a.arkham_inflow_usd, 0) + coalesce(a.arkham_outflow_usd, 0)
    + coalesce(f.fact_inflow_usd, 0) + coalesce(f.fact_outflow_usd, 0) > 0
order by 1, 2, 3
