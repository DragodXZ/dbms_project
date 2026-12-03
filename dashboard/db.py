"""Database connection, cached queries and the shared sidebar filters."""
import os

import pandas as pd
import psycopg2
import streamlit as st

# Connection string: set CMS_DSN to override, e.g.  export CMS_DSN="dbname=cms_inpatient user=me"
DSN = os.environ.get("CMS_DSN", "dbname=cms_inpatient")

# Colours from the dashboard specification
NAVY, TEAL, BLUE, GOLD, RED = "#14334C", "#238D92", "#397EAC", "#C39655", "#BF4949"
MEASURE_COLORS = {"Covered charges": GOLD, "Total payment": BLUE, "Medicare payment": TEAL}

# Discharge-weighted measures. A weighted average is SUM(discharges x average) / SUM(discharges),
# never the plain average of averages. "agg_*" are the estimated aggregate amounts.
AGG = """
    SUM(discharges)::float8                                                AS discharges,
    COUNT(*)                                                               AS observations,
    SUM(discharges * avg_covered_charge)::float8                           AS agg_charges,
    SUM(discharges * avg_total_payment)::float8                            AS agg_total,
    SUM(discharges * avg_medicare_payment)::float8                         AS agg_medicare,
    SUM(discharges * avg_covered_charge)::float8   / NULLIF(SUM(discharges), 0) AS w_charges,
    SUM(discharges * avg_total_payment)::float8    / NULLIF(SUM(discharges), 0) AS w_total,
    SUM(discharges * avg_medicare_payment)::float8 / NULLIF(SUM(discharges), 0) AS w_medicare
"""

RUCA_GROUP_SQL = """
    CASE WHEN ruca_code IS NULL OR split_part(ruca_code, '.', 1)::int = 99 THEN 'Unknown (99 / blank)'
         WHEN split_part(ruca_code, '.', 1)::int <= 3 THEN 'Metropolitan (1-3)'
         WHEN split_part(ruca_code, '.', 1)::int <= 6 THEN 'Micropolitan (4-6)'
         WHEN split_part(ruca_code, '.', 1)::int <= 9 THEN 'Small town (7-9)'
         ELSE 'Rural (10)' END
"""


@st.cache_resource
def _connect():
    con = psycopg2.connect(DSN)
    con.set_client_encoding("UTF8")  # hospital and DRG names can contain non-ASCII characters
    con.autocommit = True  # read-only dashboard: no open transaction to get stuck
    return con


def _conn():
    con = _connect()
    if con.closed:
        _connect.clear()
        con = _connect()
    return con


@st.cache_data(show_spinner=False, ttl=3600)
def query(sql, params=None):
    with _conn().cursor() as cur:
        cur.execute(sql, params)
        cols = [d[0] for d in cur.description]
        return pd.DataFrame(cur.fetchall(), columns=cols)


def derive(df):
    """Add the three payment comparison measures from the weighted averages (zero denominators -> NaN)."""
    df = df.copy()
    ok = df["w_total"] > 0
    df["diff"] = df["w_charges"] - df["w_total"]
    df["ratio_pct"] = (100 * df["w_charges"] / df["w_total"]).where(ok)
    df["medicare_share_pct"] = (100 * df["w_medicare"] / df["w_total"]).where(ok)
    return df


def sidebar_filters():
    """Draw the global filters and return them as a dict of query parameters."""
    years = query("SELECT report_year FROM drg_year GROUP BY 1 ORDER BY 1")["report_year"].tolist()
    states = query("SELECT state_abbr::text AS s FROM state ORDER BY 1")["s"].tolist()
    ruca = query("SELECT ruca_code, ruca_desc FROM ruca ORDER BY split_part(ruca_code, '.', 1)::int, ruca_code")
    drgs = query("SELECT DISTINCT ON (drg_cd) drg_cd::text AS drg_cd, drg_desc FROM drg_year ORDER BY drg_cd, report_year DESC")
    ruca_label = {r.ruca_code: f"{r.ruca_code} - {r.ruca_desc[:46]}" for r in ruca.itertuples()}
    drg_label = {r.drg_cd: f"{r.drg_cd} - {r.drg_desc[:56]}" for r in drgs.itertuples()}
    with st.sidebar:
        st.header("Filters")
        sel_years = st.multiselect("Reporting year", years, default=years)
        sel_states = st.multiselect("State", states, placeholder="All states")
        sel_ruca = st.multiselect("Rural-urban class (RUCA)", list(ruca_label), format_func=ruca_label.get, placeholder="All classes")
        sel_drg = st.selectbox("DRG", [""] + list(drg_label), format_func=lambda c: "All DRGs" if c == "" else drg_label[c])
        text = st.text_input("Hospital name, CCN, city or ZIP")
    return {"years": sel_years or years, "states": sel_states, "ruca": sel_ruca, "drg": sel_drg, "q": text.strip()}


def where(skip_years=False):
    """WHERE clause for the filters from sidebar_filters(); values are passed as query parameters."""
    parts = [
        "(cardinality(%(states)s::text[]) = 0 OR state_abbr = ANY(%(states)s::text[]))",
        "(cardinality(%(ruca)s::text[]) = 0 OR ruca_code = ANY(%(ruca)s::text[]))",
        "(%(drg)s = '' OR drg_cd = %(drg)s)",
        "(%(q)s = '' OR starts_with(ccn::text, %(q)s) OR starts_with(zip5::text, %(q)s)"
        " OR position(lower(%(q)s) in lower(provider_name)) > 0 OR position(lower(%(q)s) in lower(city_name)) > 0)",
    ]
    if not skip_years:
        parts.insert(0, "report_year = ANY(%(years)s)")
    return "WHERE " + " AND ".join(parts)


def usd(v):
    return "-" if v is None or pd.isna(v) else f"${v:,.2f}"


def big(v):
    if v is None or pd.isna(v):
        return "-"
    a = abs(v)
    return f"${v/1e12:,.2f}T" if a >= 1e12 else f"${v/1e9:,.2f}B" if a >= 1e9 else f"${v/1e6:,.1f}M" if a >= 1e6 else f"${v:,.0f}"
