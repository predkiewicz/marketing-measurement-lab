-- What a real setup sees: touchpoints made while the user's consent was active, with the start of
-- that consent period. Touches during a withdrawn period never reach tracking. consent_period_start
-- lets attribution use only touches from the period an order falls in: a revoke ends the use of
-- everything collected before it, a new grant starts fresh. Untracked users' orders still reach the
-- shop's backend (stg_orders) and show up as 'unattributed'. raw_consent exists only in this
-- simulation, to know which journeys to hide.
select
    t.*,
    p.period_start as consent_period_start
from {{ ref('stg_touchpoints') }} as t
inner join {{ ref('stg_consent_periods') }} as p
    on p.user_id = t.user_id
    and t.touch_ts >= p.period_start
    and (p.period_end is null or t.touch_ts < p.period_end)
where p.consented
