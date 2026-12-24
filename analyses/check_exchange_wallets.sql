-- largest ethereum flows in and out of the wallets labelled Luno and VALR.
-- used to find wallets that are labelled wrongly or missing a label.
-- also_in_other_direction = true means money goes both ways with that address, which usually
-- means it is one of the exchange's own wallets without a label.
with sides as (

    select
        receiver_entity_slug        as entity_slug,
        'in'                        as direction,
        receiver_address            as own_address,
        sender_address              as other_address,
        sender_entity               as other_entity,
        amount_usd
    from {{ ref('fct_stablecoin_transfers') }}
    where chain = 'ethereum'
      and receiver_entity_slug in ('luno', 'valr')
      and transfer_classification != 'internal_transfer'

    union all

    select
        sender_entity_slug,
        'out',
        sender_address,
        receiver_address,
        receiver_entity,
        amount_usd
    from {{ ref('fct_stablecoin_transfers') }}
    where chain = 'ethereum'
      and sender_entity_slug in ('luno', 'valr')
      and transfer_classification != 'internal_transfer'

),

pairs as (

    select
        entity_slug,
        direction,
        own_address,
        other_address,
        any_value(other_entity)     as other_entity,
        count(*)                    as transfers,
        sum(amount_usd)             as usd
    from sides
    group by 1, 2, 3, 4

),

both_ways as (

    select entity_slug, other_address
    from sides
    group by 1, 2
    having count(distinct direction) = 2

)

select
    p.entity_slug,
    p.direction,
    p.own_address,
    w.address_role                  as own_address_role,
    w.label_source                  as own_label_source,
    p.other_address,
    p.other_entity,
    b.other_address is not null     as also_in_other_direction,
    p.transfers,
    round(p.usd)                    as usd,
    round(safe_divide(p.usd, sum(p.usd) over (partition by p.entity_slug, p.direction)), 3)
                                    as share_of_direction
from pairs as p
left join {{ ref('dim_entity_wallets') }} as w
    on  w.chain = 'ethereum'
    and w.wallet_address = p.own_address
left join both_ways as b
    on  b.entity_slug = p.entity_slug
    and b.other_address = p.other_address
where true
qualify row_number() over (partition by p.entity_slug, p.direction order by p.usd desc) <= 25
order by p.entity_slug, p.direction, usd desc
