"""Page 1: Medicare Overview. High-level view of the published inpatient activity."""
import plotly.express as px
import streamlit as st

from db import AGG, BLUE, GOLD, NAVY, RED, RUCA_GROUP_SQL, TEAL, big, query, sidebar_filters, where

st.set_page_config(page_title="Medicare Overview", layout="wide")
st.title("Medicare Overview")
st.caption("Reported inpatient activity in the CMS file, 2013-2024. Each row of the source is a hospital + DRG + year "
           "aggregate, so discharges are reported stays, not unique patients.")

f = sidebar_filters()
W = where()
W_ALL_YEARS = where(skip_years=True)  # annual charts show every year whatever the year filter says

# ---------------------------------------------------------------- KPI cards
tot = query(f"""SELECT {AGG}, COUNT(DISTINCT ccn) AS hospitals, COUNT(DISTINCT drg_cd) AS drgs,
                       COUNT(DISTINCT state_abbr) AS states FROM vw_cms_details {W}""", f).iloc[0]
if not tot["observations"]:
    st.warning("No rows match the current filters.")
    st.stop()
a, b, c, d = st.columns(4)
a.metric("Total reported discharges", f"{int(tot.discharges):,}")
b.metric("Hospitals", f"{int(tot.hospitals):,}")
c.metric("DRGs", f"{int(tot.drgs):,}")
d.metric("Reporting states", f"{int(tot.states):,}")
e, g, h = st.columns(3)
e.metric("Published observations", f"{int(tot.observations):,}")
g.metric("Estimated aggregate total payments", big(tot.agg_total))
h.metric("Estimated aggregate Medicare payments", big(tot.agg_medicare))
st.caption("Aggregate payments are estimates: SUM(discharges x published average), built from CMS's rounded averages.")

# ---------------------------------------------------------------- annual utilisation, participation, growth
yr = query(f"""SELECT report_year AS year, SUM(discharges)::float8 AS discharges, COUNT(DISTINCT ccn) AS hospitals
               FROM vw_cms_details {W_ALL_YEARS} GROUP BY 1 ORDER BY 1""", f)
yr["growth_pct"] = 100 * yr["discharges"].pct_change()
l, r = st.columns(2)
with l:
    st.subheader("Annual inpatient utilization")
    st.plotly_chart(px.line(yr, x="year", y="discharges", markers=True, color_discrete_sequence=[NAVY],
                            labels={"discharges": "Reported discharges"}), width="stretch")
with r:
    st.subheader("Annual hospital participation")
    st.plotly_chart(px.line(yr, x="year", y="hospitals", markers=True, color_discrete_sequence=[TEAL],
                            labels={"hospitals": "Distinct hospitals (CCN)"}), width="stretch")
st.subheader("Year-over-year utilization growth")
g_df = yr.dropna(subset=["growth_pct"]).assign(direction=lambda x: x["growth_pct"].ge(0).map({True: "Growth", False: "Decline"}))
st.plotly_chart(px.bar(g_df, x="year", y="growth_pct", color="direction", color_discrete_map={"Growth": TEAL, "Decline": RED},
                       labels={"growth_pct": "Change vs previous year (%)"}), width="stretch")
st.caption("Trends show changes in reported activity (hospitals joining or leaving the file, coverage and billing rules, "
           "the COVID-19 period). They are not evidence of changes in disease prevalence or of their causes.")

# ---------------------------------------------------------------- map and RUCA donut
l, r = st.columns([3, 2])
with l:
    st.subheader("State-wise discharge distribution")
    st_df = query(f"SELECT state_abbr::text AS state, SUM(discharges)::float8 AS discharges FROM vw_cms_details {W} GROUP BY 1", f)
    st.plotly_chart(px.choropleth(st_df, locations="state", locationmode="USA-states", color="discharges", scope="usa",
                                  color_continuous_scale=["#E8EEF4", BLUE, NAVY], labels={"discharges": "Discharges"}),
                    width="stretch")
with r:
    st.subheader("Rural vs urban utilization")
    ru = query(f"SELECT {RUCA_GROUP_SQL} AS grp, SUM(discharges)::float8 AS discharges FROM vw_cms_details {W} GROUP BY 1", f)
    st.plotly_chart(px.pie(ru, names="grp", values="discharges", hole=0.55,
                           color_discrete_sequence=[NAVY, BLUE, TEAL, GOLD, "#9AA5B1"]), width="stretch")
    st.caption("RUCA = rural-urban commuting area code of the hospital's ZIP code.")

# ---------------------------------------------------------------- top 10 hospitals and DRGs
l, r = st.columns(2)
with l:
    st.subheader("Top 10 hospitals by discharges")
    hosp = query(f"""SELECT ccn::text AS ccn, (array_agg(provider_name ORDER BY report_year DESC))[1] AS hospital,
                            SUM(discharges)::float8 AS discharges
                     FROM vw_cms_details {W} GROUP BY ccn ORDER BY discharges DESC LIMIT 10""", f)
    st.plotly_chart(px.bar(hosp.sort_values("discharges"), x="discharges", y="hospital", orientation="h",
                           hover_data=["ccn"], color_discrete_sequence=[NAVY], labels={"hospital": ""}), width="stretch")
with r:
    st.subheader("Top 10 DRGs by discharges")
    drg = query(f"""SELECT drg_cd::text AS drg, (array_agg(drg_desc ORDER BY report_year DESC))[1] AS description,
                           SUM(discharges)::float8 AS discharges
                    FROM vw_cms_details {W} GROUP BY drg_cd ORDER BY discharges DESC LIMIT 10""", f)
    st.plotly_chart(px.bar(drg.sort_values("discharges"), x="discharges", y="drg", orientation="h",
                           hover_data=["description"], color_discrete_sequence=[TEAL], labels={"drg": "DRG"}), width="stretch")

with st.expander("Definitions and how to read this page"):
    st.markdown("""
- **Discharges** are reported stays summed over the hospital-DRG-year rows shown; one patient can appear in several rows.
- **Hospitals / DRGs / states** count distinct CCNs, DRG codes and state codes in the filtered rows.
- **Year-over-year growth** = 100 x (this year - previous year) / previous year, shown for every year regardless of the year filter.
- Hospitals appear in the file only when they report at least 11 discharges for a DRG (CMS suppresses smaller counts), so the data omits small volumes.
- Source: Centers for Medicare & Medicaid Services, Medicare Inpatient Hospitals by Provider and Service.
""")
