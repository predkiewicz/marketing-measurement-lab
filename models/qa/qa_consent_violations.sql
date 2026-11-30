-- Tracked touches made while the user's consent was withdrawn. In a real setup this reads the
-- tracking feed against the consent log: any row is a compliance incident (a tag that fired anyway,
-- a server-side event sent regardless of consent): alert whoever owns tracking, delete the data.
-- Built from the raw consent log with "latest change before the touch", independent of
-- stg_consent_periods, so it also catches a bug in staging. Must stay empty.
with latest_change as (
    select
        t.touchpoint_id,
        ch.change_ts,
        ch.consented,
        row_number() over (partition by t.touchpoint_id order by ch.change_ts desc) as recency
    from {{ ref('stg_touchpoints_consented') }} as t
    inner join {{ ref('raw_consent_changes') }} as ch
        on ch.user_id = t.user_id and ch.change_ts <= t.touch_ts
)

select t.touchpoint_id, t.user_id, t.channel, t.touch_ts, l.change_ts as withdrawn_since
from {{ ref('stg_touchpoints_consented') }} as t
inner join {{ ref('raw_consent') }} as c on c.user_id = t.user_id
left join latest_change as l on l.touchpoint_id = t.touchpoint_id and l.recency = 1
where not coalesce(l.consented, c.consented)
