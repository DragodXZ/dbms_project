"""Page 2: Hospital & State Analysis. Compares hospital utilization and reported payments across locations."""
import pandas as pd
import plotly.express as px
import streamlit as st

from db import AGG, BLUE, GOLD, MEASURE_COLORS, NAVY, RUCA_GROUP_SQL, TEAL, derive, query, sidebar_filters, usd, where

st.set_page_config(page_title="Hospital & State Analysis", layout="wide")
st.title("Hospital & State Analysis")
st.caption("Compares hospitals and states by volume and by discharge-weighted charges and payments. "
           "One row of the source is a hospital + DRG + year, so a hospital appears once per year it reports.")

f = sidebar_filters()
W = where()
W_ALL_YEARS = where(skip_years=True)

# One query at hospital-year level feeds every chart and the table (additive sums, so we can re-aggregate safely).
hy = query(f"""
    SELECT report_year AS year, ccn::text AS ccn, provider_name AS hospital, state_abbr::text AS state, city_name AS city,
           zip5::text AS zip, COALESCE(ruca_desc, 'Unknown') AS ruca, {RUCA_GROUP_SQL} AS ruca_group,
           COUNT(DISTINCT drg_cd) AS drgs, {AGG}
    FROM vw_cms_details {W}
    GROUP BY report_year, ccn, provider_name, state_abbr, city_name, zip5, ruca_code, ruca_desc""", f)
if hy.empty:
    st.warning("No rows match the current filters.")
    st.stop()

SUMS = ["discharges", "observations", "agg_charges", "agg_total", "agg_medicare"]


def regroup(df, by):
    """Sum the additive columns, then recompute the weighted averages (never average the averages)."""
    g = df.groupby(by, as_index=False)[SUMS].sum()
    g["w_charges"] = g["agg_charges"] / g["discharges"]
    g["w_total"] = g["agg_total"] / g["discharges"]
    g["w_medicare"] = g["agg_medicare"] / g["discharges"]
    return derive(g)


# ---------------------------------------------------------------- KPI cards
n_hosp = hy["ccn"].nunique()
n_hy = len(hy)
t = regroup(hy.assign(all="all"), "all").iloc[0]
a, b, c = st.columns(3)
a.metric("Distinct hospitals", f"{n_hosp:,}")
b.metric("Total discharges", f"{int(t.discharges):,}")
c.metric("Average discharges per hospital-year", f"{t.discharges / n_hy:,.0f}")
d, e, g = st.columns(3)
d.metric("Weighted avg covered charges", usd(t.w_charges))
e.metric("Weighted avg total payment", usd(t.w_total))
g.metric("Weighted avg Medicare payment", usd(t.w_medicare))
st.caption(f"{n_hy:,} hospital-years. With several years selected, discharges per hospital is computed per hospital-year "
           "so a hospital reporting in many years is not counted as many hospitals.")

# ---------------------------------------------------------------- top hospitals + state map
hosp = regroup(hy.merge(hy.sort_values("year").groupby("ccn")["hospital"].last().rename("name"), on="ccn"), ["ccn", "name"])
l, r = st.columns(2)
with l:
    st.subheader("Top 10 hospitals by discharges")
    top = hosp.nlargest(10, "discharges").sort_values("discharges")
    st.plotly_chart(px.bar(top, x="discharges", y="name", orientation="h", hover_data=["ccn"], color_discrete_sequence=[NAVY],
                           labels={"name": "", "discharges": "Discharges"}), width="stretch")
states = regroup(hy, "state")
states["hospitals"] = states["state"].map(hy.groupby("state")["ccn"].nunique())
with r:
    st.subheader("Hospital utilization by state")
    st.plotly_chart(px.choropleth(states, locations="state", locationmode="USA-states", color="discharges", scope="usa",
                                  hover_data={"hospitals": True}, color_continuous_scale=["#E8EEF4", BLUE, NAVY],
                                  labels={"discharges": "Discharges"}), width="stretch")

# ---------------------------------------------------------------- RUCA donut + rural/urban payments
l, r = st.columns(2)
with l:
    st.subheader("Hospital distribution by rural-urban class")
    ru_n = hy.groupby("ruca_group").size().rename("hospital_years").reset_index()
    st.plotly_chart(px.pie(ru_n, names="ruca_group", values="hospital_years", hole=0.55,
                           color_discrete_sequence=[NAVY, BLUE, TEAL, GOLD, "#9AA5B1"]), width="stretch")
    st.caption("Counted in hospital-years, so a hospital reporting in several years counts once per year.")
with r:
    st.subheader("Rural vs urban payment")
    ru = regroup(hy, "ruca_group")
    long = ru.melt(id_vars="ruca_group", value_vars=["w_charges", "w_total", "w_medicare"], var_name="Measure", value_name="USD")
    long["Measure"] = long["Measure"].map({"w_charges": "Covered charges", "w_total": "Total payment", "w_medicare": "Medicare payment"})
    st.plotly_chart(px.bar(long, x="ruca_group", y="USD", color="Measure", barmode="group", color_discrete_map=MEASURE_COLORS,
                           labels={"ruca_group": "", "USD": "Weighted average (USD)"}), width="stretch")

# ---------------------------------------------------------------- state payment comparison
st.subheader("State-wise payment comparison")
n_states = st.slider("Number of states (largest by discharges)", 5, 25, 12)
sp = states.nlargest(n_states, "discharges")
long = sp.melt(id_vars="state", value_vars=["w_charges", "w_total", "w_medicare"], var_name="Measure", value_name="USD")
long["Measure"] = long["Measure"].map({"w_charges": "Covered charges", "w_total": "Total payment", "w_medicare": "Medicare payment"})
st.plotly_chart(px.bar(long, x="state", y="USD", color="Measure", barmode="group", color_discrete_map=MEASURE_COLORS,
                       labels={"state": "State", "USD": "Weighted average (USD)"}), width="stretch")

# ---------------------------------------------------------------- scatter, trend, DRG diversity
l, r = st.columns(2)
with l:
    st.subheader("Hospital volume vs payment")
    st.plotly_chart(px.scatter(hosp, x="discharges", y="w_total", log_x=True, hover_data=["name", "ccn"], opacity=0.5,
                               color_discrete_sequence=[BLUE],
                               labels={"discharges": "Total discharges (log scale)", "w_total": "Weighted avg total payment (USD)"}),
                    width="stretch")
with r:
    st.subheader("Hospital utilization over time")
    tr = query(f"""SELECT report_year AS year, SUM(discharges)::float8 AS discharges, COUNT(DISTINCT ccn) AS hospitals
                   FROM vw_cms_details {W_ALL_YEARS} GROUP BY 1 ORDER BY 1""", f)
    st.plotly_chart(px.line(tr, x="year", y="discharges", markers=True, hover_data=["hospitals"], color_discrete_sequence=[TEAL],
                            labels={"discharges": "Discharges"}), width="stretch")
st.subheader("Hospital DRG diversity")
div = hy.nlargest(10, "drgs").assign(label=lambda x: x["hospital"].str.slice(0, 38) + " (" + x["year"].astype(str) + ")")
st.plotly_chart(px.bar(div.sort_values("drgs"), x="drgs", y="label", orientation="h", color_discrete_sequence=[GOLD],
                       labels={"drgs": "Distinct DRGs reported", "label": ""}), width="stretch")

# ---------------------------------------------------------------- hospital detail table + drill-down
st.subheader("Hospital detail")
table = hy.assign(ratio_pct=lambda x: 100 * x["w_charges"] / x["w_total"].where(x["w_total"] > 0))
table = table.sort_values("discharges", ascending=False)[
    ["ccn", "hospital", "year", "state", "city", "zip", "ruca", "drgs", "discharges", "w_charges", "w_total", "w_medicare", "ratio_pct"]]
st.dataframe(table.head(300), hide_index=True, width="stretch", column_config={
    "ccn": "CCN", "hospital": "Provider", "year": st.column_config.NumberColumn("Year", format="%d"), "state": "State",
    "city": "City", "zip": "ZIP", "ruca": "RUCA class", "drgs": st.column_config.NumberColumn("Reported DRGs", format="%d"),
    "discharges": st.column_config.NumberColumn("Discharges", format="%d"),
    "w_charges": st.column_config.NumberColumn("Avg covered charges", format="$%.2f"),
    "w_total": st.column_config.NumberColumn("Avg total payment", format="$%.2f"),
    "w_medicare": st.column_config.NumberColumn("Avg Medicare payment", format="$%.2f"),
    "ratio_pct": st.column_config.NumberColumn("Charge-to-payment ratio %", format="%.1f")})
st.caption("Showing the 300 hospital-years with the most discharges. The download has all of them.")
st.download_button("Download hospital detail (CSV)", table.to_csv(index=False), "hospital_detail.csv", "text/csv")

choices = dict(zip(hosp.nlargest(300, "discharges")["ccn"], hosp.nlargest(300, "discharges")["ccn"] + " - " + hosp.nlargest(300, "discharges")["name"]))
pick = st.selectbox("Drill down into a hospital's DRGs", [""] + list(choices), format_func=lambda x: "Choose a hospital" if x == "" else choices[x])
if pick:
    det = query(f"""SELECT report_year AS year, drg_cd::text AS drg, drg_desc AS description, discharges,
                           avg_covered_charge::float8 AS avg_covered_charge, avg_total_payment::float8 AS avg_total_payment,
                           avg_medicare_payment::float8 AS avg_medicare_payment
                    FROM vw_cms_details {W} AND ccn = %(ccn)s ORDER BY report_year DESC, discharges DESC""", {**f, "ccn": pick})
    st.dataframe(det, hide_index=True, width="stretch")
    st.download_button("Download this hospital's DRGs (CSV)", det.to_csv(index=False), f"{pick}_drgs.csv", "text/csv")

with st.expander("Definitions and how to read this page"):
    st.markdown("""
- **Weighted average** = SUM(discharges x average) / SUM(discharges), recomputed from additive sums whenever rows are combined.
- **Charge-to-payment ratio (%)** = 100 x weighted covered charges / weighted total payment. Charges are not payments.
- **Hospital-year:** one hospital in one reporting year. Rural-urban shares are counted in hospital-years to avoid counting a hospital twice.
- Compare hospitals on the same DRG and year (use the DRG and year filters) before reading a payment difference as meaningful: case mix differs.
- RUCA classes come from the ZIP code of the hospital in that year; blank or code 99 is shown as Unknown.
""")
