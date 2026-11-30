"""Write docs/dashboard.html: one self-contained page to explore the build, per channel and per region.

Usage: python scripts/dashboard.py   (after dbt build)
Reads target/lab.duckdb, embeds the panels and result tables as JSON in scripts/dashboard_template.html.
No server, no new dependency: open the file in a browser.

The export reconciles with the marts before it writes: daily spend, attributed customers and revenue
must add up to fct_channel_roas and fct_channel_cac. A stale or half-built database stops here.
"""
import json
import re
from datetime import date
from pathlib import Path

import duckdb

ROOT = Path(__file__).resolve().parent.parent
TEMPLATE = ROOT / "scripts" / "dashboard_template.html"
OUT = ROOT / "docs" / "dashboard.html"

PANELS = {
    # channel x day: spend, touches and the credit each attribution model gives (by order date)
    "channel_daily": """
        with credit as (
            select a.channel, cast(o.order_ts as date) as day,
                   sum(a.last_click_weight) as orders_lc, sum(a.position_based_weight) as orders_pb,
                   sum(a.revenue_eur * a.last_click_weight) as revenue_lc,
                   sum(a.revenue_eur * a.position_based_weight) as revenue_pb
            from fct_attribution as a inner join stg_orders as o using (order_id)
            group by all
        ),
        touches as (
            select channel, cast(touch_ts as date) as day, count(*) as touchpoints
            from stg_touchpoints group by all
        ),
        spend as (select channel, spend_date as day, sum(spend_eur) as spend from raw_ad_spend group by all),
        -- affiliate cost is the commission on last-click revenue, as in fct_channel_roas
        fee as (select cost_eur / revenue_last_click as fee from fct_channel_roas where channel = 'affiliate'),
        keys as (
            select channel, day from credit union select channel, day from touches
            union select channel, day from spend
        )
        select k.channel, strftime(k.day, '%Y-%m-%d') as day,
               round(case when k.channel = 'affiliate' then coalesce(c.revenue_lc, 0) * (select fee from fee)
                          else coalesce(s.spend, 0) end, 2) as spend,
               coalesce(t.touchpoints, 0) as touchpoints,
               coalesce(c.orders_lc, 0)::double as orders_lc, round(coalesce(c.orders_pb, 0), 4) as orders_pb,
               round(coalesce(c.revenue_lc, 0), 2) as revenue_lc, round(coalesce(c.revenue_pb, 0), 2) as revenue_pb
        from keys as k
        left join credit as c using (channel, day)
        left join touches as t using (channel, day)
        left join spend as s using (channel, day)
        order by 2, 1""",
    "holdout": """
        select test_channel as channel, strftime(holdout_date, '%Y-%m-%d') as day, region_code as region,
               is_holdout_region::int as held_out, is_test_period::int as test_period,
               conversions_total, conversions_channel
        from raw_holdout_daily order by 1, 2, 3""",
    "geo": """
        select strftime(geo_date, '%Y-%m-%d') as day, region_code as region, conversions, campaign_spend_eur as spend
        from raw_geo_daily order by 1, 2""",
    "steps": """
        select test_channel as channel, week, region_code as region, spend_multiplier as multiplier, conversions
        from raw_budget_steps order by 1, 2, 3""",
    "regions": "select region_code as region, region_name as name, population_m, test_group from raw_geo_regions order by 1",
}
TABLES = [
    "fct_channel_decisions", "fct_channel_incrementality", "fct_response_curves", "fct_channel_cac",
    "fct_channel_roas", "fct_channel_cashflow", "fct_channel_lifetime", "fct_consent_impact",
    "fct_geo_test", "fct_budget_scenario", "fct_budget_allocation", "fct_blended_cac",
]


def panel(con, sql):
    cur = con.execute(sql)
    return {"cols": [d[0] for d in cur.description], "rows": cur.fetchall()}


def records(con, table):
    cur = con.execute(f"select * from {table}")
    cols = [d[0] for d in cur.description]
    return [dict(zip(cols, row)) for row in cur.fetchall()]


def reconcile(con):
    """The daily panel must add up to the marts it is cut from (to the cent / customer)."""
    bad = con.execute(f"""
        with d as ({PANELS['channel_daily']})
        select r.channel, sum(d.spend) as spend, r.cost_eur, sum(d.orders_lc) as lc, c.customers_last_click,
               sum(d.orders_pb) as pb, c.customers_position_based, sum(d.revenue_pb) as rev_pb, r.revenue_position_based
        from d inner join fct_channel_roas as r using (channel) inner join fct_channel_cac as c using (channel)
        group by r.channel, r.cost_eur, c.customers_last_click, c.customers_position_based, r.revenue_position_based
        -- tolerance = the per-row rounding of the panel (at most half a cent per day, about 110 days)
        having abs(sum(d.spend) - r.cost_eur) > 0.6 or abs(sum(d.orders_lc) - c.customers_last_click) > 0.001
            or abs(sum(d.orders_pb) - c.customers_position_based) > 0.01
            or abs(sum(d.revenue_pb) - r.revenue_position_based) > 0.6""").fetchall()
    assert not bad, f"dashboard panel does not reconcile with the marts (rebuild with dbt build): {bad}"
    weights = con.execute("""
        select count(*) from (select order_id from fct_attribution group by 1
                              having abs(sum(position_based_weight) - 1) > 1e-9 or sum(last_click_weight) != 1)""").fetchone()[0]
    assert weights == 0, f"{weights} orders do not carry exactly one credit: the database holds a broken build"


def default(o):
    return float(o) if hasattr(o, "as_integer_ratio") or type(o).__name__ == "Decimal" else str(o)


def main():
    con = duckdb.connect(str(ROOT / "target" / "lab.duckdb"), read_only=True)
    reconcile(con)
    geo_start = re.search(r'geo_test_start:\s*"([\d-]+)"', (ROOT / "dbt_project.yml").read_text()).group(1)
    data = {
        "built": date.today().isoformat(),
        "geo_test_start": geo_start,
        "panels": {k: panel(con, q) for k, q in PANELS.items()},
        "tables": {t: records(con, t) for t in TABLES},
    }
    blob = json.dumps(data, default=default, separators=(",", ":")).replace("</", "<\\/")
    html = TEMPLATE.read_text().replace("/*__DATA__*/null", blob)
    OUT.write_text(html)
    print(f"wrote {OUT.relative_to(ROOT)} ({OUT.stat().st_size / 1024:.0f} KB)")


if __name__ == "__main__":
    main()
