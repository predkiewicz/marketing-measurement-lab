-- Intake checks that span columns or tables: what a single-column test cannot see.
-- Every row returned is a broken record. Bounds come from vars, not from the data under test.
select 'first order outside the observed window' as problem, order_id as record
from {{ ref('raw_orders') }}
where order_ts < cast('{{ var("data_start") }}' as timestamp)
    -- a first order needs its full value horizon observed, or its customer value is cut short
    or order_ts > cast('{{ var("observed_until") }}' as timestamp) - interval {{ var("value_horizon_days") }} day

union all
select 'repeat order before its first order, after the data ends, or for another user', r.repeat_order_id
from {{ ref('raw_repeat_orders') }} as r
inner join {{ ref('raw_orders') }} as o on o.order_id = r.first_order_id
where r.order_ts <= o.order_ts
    or r.order_ts > cast('{{ var("observed_until") }}' as timestamp)
    or r.user_id != o.user_id

union all
select 'touchpoint outside the data window', touchpoint_id
from {{ ref('raw_touchpoints') }}
where touch_ts < cast('{{ var("data_start") }}' as timestamp) - interval {{ var("lookback_days") }} day
    or touch_ts > cast('{{ var("observed_until") }}' as timestamp)

union all
select 'channel conversions above total conversions', test_channel || ' ' || holdout_date || ' ' || region_code
from {{ ref('raw_holdout_daily') }}
where conversions_channel > conversions_total

union all
select 'more consents than banner views', landing_channel || ' ' || device
from {{ ref('raw_consent_banner') }}
where accepted > banner_views

union all
-- a consent change comes after the banner decision on the first visit, inside the data window,
-- and flips the state: a second revoke without a grant in between is a broken log
select 'consent change before the first visit, outside the window, or not a change', ch.user_id || ' ' || ch.change_ts
from (
    select ch.*,
        coalesce(lag(ch.consented) over (partition by ch.user_id order by ch.change_ts), c.consented) as state_before
    from {{ ref('raw_consent_changes') }} as ch
    inner join {{ ref('raw_consent') }} as c on c.user_id = ch.user_id
) as ch
where ch.consented = ch.state_before
    or ch.change_ts > cast('{{ var("observed_until") }}' as timestamp)
    or ch.change_ts <= (select min(t.touch_ts) from {{ ref('raw_touchpoints') }} as t where t.user_id = ch.user_id)

union all
select 'ad spend outside the data window', spend_date || ' ' || channel
from {{ ref('raw_ad_spend') }}
where spend_date < cast('{{ var("data_start") }}' as date)
    or spend_date > cast('{{ var("observed_until") }}' as date)

union all
-- the geo readout assumes control regions and the pre-period carry no campaign spend
select 'campaign spend in a control region or before the test start', g.geo_date || ' ' || g.region_code
from {{ ref('raw_geo_daily') }} as g
inner join {{ ref('raw_geo_regions') }} as r on r.region_code = g.region_code
where g.campaign_spend_eur > 0
    and (r.test_group = 'control' or g.geo_date < cast('{{ var("geo_test_start") }}' as date))

union all
-- a holdout region during the test has the channel switched off: any channel conversion means it was still on
select 'channel still on in a holdout region during the test', test_channel || ' ' || holdout_date || ' ' || region_code
from {{ ref('raw_holdout_daily') }}
where is_holdout_region and is_test_period and conversions_channel > 0

union all
-- panels: every region on every day or week, and no missing day in the geo series
select 'geo panel misses a region', cast(geo_date as varchar)
from {{ ref('raw_geo_daily') }}
group by geo_date
having count(*) != (select count(*) from {{ ref('raw_geo_regions') }})

union all
select 'geo panel misses a day', cast(count(distinct geo_date) as varchar)
from {{ ref('raw_geo_daily') }}
having count(distinct geo_date) != datediff('day', min(geo_date), max(geo_date)) + 1

union all
select 'holdout panel misses a region', test_channel || ' ' || holdout_date
from {{ ref('raw_holdout_daily') }}
group by test_channel, holdout_date
having count(*) != (select count(*) from {{ ref('raw_geo_regions') }})

union all
select 'budget-step panel misses a region', test_channel || ' week ' || week
from {{ ref('raw_budget_steps') }}
group by test_channel, week
having count(*) != (select count(*) from {{ ref('raw_geo_regions') }})

union all
-- a duplicate purchase event repeats the same order; a different user or amount is an amendment,
-- which belongs in its own feed (stg_orders would keep one version at random)
select 'duplicate order event with a different user or amount', order_id
from {{ ref('raw_orders') }}
group by order_id
having count(distinct user_id) > 1 or count(distinct revenue_eur) > 1
