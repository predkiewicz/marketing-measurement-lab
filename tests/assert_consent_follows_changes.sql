-- A touch is tracked exactly when consent was active at that moment: the latest change before the
-- touch, or else the banner decision. This is the "latest change" formulation; the model uses
-- consent periods, so the two check each other. Returns touches tracked while consent was
-- withdrawn, and touches missing although consent was active (a user who gave consent again is
-- tracked again).
with latest_change as (
    select
        t.touchpoint_id,
        ch.consented,
        row_number() over (partition by t.touchpoint_id order by ch.change_ts desc) as recency
    from {{ ref('stg_touchpoints') }} as t
    inner join {{ ref('raw_consent_changes') }} as ch
        on ch.user_id = t.user_id and ch.change_ts <= t.touch_ts
),

expected as (
    select t.touchpoint_id, coalesce(l.consented, c.consented) as should_be_tracked
    from {{ ref('stg_touchpoints') }} as t
    inner join {{ ref('raw_consent') }} as c on c.user_id = t.user_id
    left join latest_change as l on l.touchpoint_id = t.touchpoint_id and l.recency = 1
)

select e.touchpoint_id, e.should_be_tracked
from expected as e
left join {{ ref('stg_touchpoints_consented') }} as s on s.touchpoint_id = e.touchpoint_id
where e.should_be_tracked != (s.touchpoint_id is not null)
