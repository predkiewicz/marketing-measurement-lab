-- Consent as periods per user: from the banner decision on the first visit, then one period per
-- change in the privacy settings (revoke, grant again). period_end is the next change, NULL while
-- open. The banner period starts at 1900-01-01, i.e. before any data. A revoke ends a period, and a
-- new grant starts a new one: tracking collected in an earlier period is not used after the revoke.
with starts as (
    select user_id, consented, cast('1900-01-01' as timestamp) as period_start
    from {{ ref('raw_consent') }}
    union all
    select user_id, consented, change_ts
    from {{ ref('raw_consent_changes') }}
)

select
    user_id,
    consented,
    period_start,
    lead(period_start) over (partition by user_id order by period_start) as period_end
from starts
