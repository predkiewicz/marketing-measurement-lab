-- Withdrawal means stop, a new grant means a new start. In the consent-only attribution, an order
-- placed while consent was withdrawn has no tracked credit, and no credited touch is older than the
-- latest revoke before its order. Built from the raw consent log, not from stg_consent_periods.
with orders as (
    select
        o.order_id,
        o.order_ts,
        (select max(ch.change_ts) from {{ ref('raw_consent_changes') }} as ch
         where ch.user_id = o.user_id and ch.change_ts <= o.order_ts and not ch.consented) as last_revoke,
        coalesce(
            (select ch.consented from {{ ref('raw_consent_changes') }} as ch
             where ch.user_id = o.user_id and ch.change_ts <= o.order_ts
             order by ch.change_ts desc limit 1),
            c.consented) as consent_at_order
    from {{ ref('stg_orders') }} as o
    left join {{ ref('raw_consent') }} as c on c.user_id = o.user_id
)

select a.order_id, a.touchpoint_id, a.channel, o.consent_at_order, o.last_revoke, t.touch_ts
from {{ ref('fct_attribution_consented') }} as a
inner join orders as o on o.order_id = a.order_id
left join {{ ref('stg_touchpoints') }} as t on t.touchpoint_id = a.touchpoint_id
where a.channel != 'unattributed'
    and (not o.consent_at_order or t.touch_ts < o.last_revoke)
