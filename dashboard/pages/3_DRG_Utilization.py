"""Page 3: DRG Utilization Analysis. Which service groups account for reported utilization and payment variation."""
import pandas as pd
import plotly.express as px
import streamlit as st

from db import AGG, BLUE, GOLD, MEASURE_COLORS, NAVY, RED, TEAL, derive, query, sidebar_filters, usd, where

st.set_page_config(page_title="DRG Utilization", layout="wide")
st.title("DRG Utilization Analysis")
st.caption("Diagnosis-related groups (DRGs) classify inpatient stays. 'MCC' means major complication or comorbidity. "
           "Descriptions are the exact CMS wording for each year.")

f = sidebar_filters()
W = where()

# One query at DRG-year level feeds most charts (additive sums, re-aggregated in pandas).
dy = query(f"""
    SELECT report_year AS year, drg_cd::text AS drg, drg_desc AS description, COUNT(DISTINCT ccn) AS hospitals, {AGG}
    FROM vw_cms_details {W} GROUP BY report_year, drg_cd, drg_desc""", f)
if dy.empty:
    st.warning("No rows match the current filters.")
    st.stop()
n_hosp = int(query(f"SELECT COUNT(DISTINCT ccn) AS n FROM vw_cms_details {W}", f).iloc[0]["n"])

SUMS = ["discharges", "observations", "agg_charges", "agg_total", "agg_medicare"]


def regroup(df, by):
    g = df.groupby(by, as_index=False)[SUMS].sum()
    g["w_charges"] = g["agg_charges"] / g["discharges"]
    g["w_total"] = g["agg_total"] / g["discharges"]
    g["w_medicare"] = g["agg_medicare"] / g["discharges"]
    return derive(g)


latest_desc = dy.sort_values("year").groupby("drg")["description"].last()
drg = regroup(dy, "drg")
drg["description"] = drg["drg"].map(latest_desc)

# ---------------------------------------------------------------- KPI cards
min_dis = st.sidebar.slider("Minimum discharges for payment rankings", 0, 10000, 1000, step=250,
                            help="Keeps DRGs with very few discharges out of the 'highest payment' views.")
pay_rank = drg[drg["discharges"] >= min_dis]
top_vol = drg.nlargest(1, "discharges").iloc[0]
a, b, c = st.columns(3)
a.metric("Distinct DRG codes", f"{drg['drg'].nunique():,}")
b.metric("Total discharges", f"{int(drg['discharges'].sum()):,}")
c.metric("Distinct reporting hospitals", f"{n_hosp:,}")
d, e, g = st.columns(3)
d.metric("Highest-volume DRG", f"{top_vol.drg}", f"{int(top_vol.discharges):,} discharges", delta_color="off")
if len(pay_rank):
    top_pay = pay_rank.nlargest(1, "w_medicare").iloc[0]
    e.metric(f"Highest-payment DRG (>= {min_dis:,} discharges)", f"{top_pay.drg}", f"{usd(top_pay.w_medicare)} Medicare", delta_color="off")
else:
    e.metric("Highest-payment DRG", "-")
g.metric("Weighted avg Medicare payment", usd(drg["agg_medicare"].sum() / drg["discharges"].sum()))
st.caption(f"Highest-volume: {top_vol.description}.")

# ---------------------------------------------------------------- rankings
l, r = st.columns(2)
with l:
    st.subheader("Top 10 DRGs by discharges")
    top = drg.nlargest(10, "discharges").sort_values("discharges")
    st.plotly_chart(px.bar(top, x="discharges", y="drg", orientation="h", hover_data=["description"],
                           color_discrete_sequence=[NAVY], labels={"drg": "DRG", "discharges": "Discharges"}), width="stretch")
with r:
    st.subheader("Top 10 DRGs by Medicare payment")
    top = pay_rank.nlargest(10, "w_medicare").sort_values("w_medicare")
    st.plotly_chart(px.bar(top, x="w_medicare", y="drg", orientation="h", hover_data=["description", "discharges"],
                           color_discrete_sequence=[TEAL], labels={"drg": "DRG", "w_medicare": "Weighted avg Medicare payment (USD)"}),
                    width="stretch")

# ---------------------------------------------------------------- treemap + financial comparison
l, r = st.columns(2)
with l:
    st.subheader("DRG discharge share")
    tm = drg.nlargest(40, "discharges")[["drg", "description", "discharges"]].copy()
    rest = drg["discharges"].sum() - tm["discharges"].sum()
    if rest > 0:
        tm = pd.concat([tm, pd.DataFrame({"drg": ["Other DRGs"], "description": [""], "discharges": [rest]})])
    st.plotly_chart(px.treemap(tm, path=["drg"], values="discharges", hover_data=["description"],
                               color_discrete_sequence=px.colors.sequential.Blues_r), width="stretch")
    st.caption("The 40 largest DRGs; all others combined.")
with r:
    st.subheader("DRG financial comparison")
    cmp = drg.nlargest(10, "discharges")
    long = cmp.melt(id_vars="drg", value_vars=["w_charges", "w_total", "w_medicare"], var_name="Measure", value_name="USD")
    long["Measure"] = long["Measure"].map({"w_charges": "Covered charges", "w_total": "Total payment", "w_medicare": "Medicare payment"})
    st.plotly_chart(px.bar(long, x="drg", y="USD", color="Measure", barmode="group", color_discrete_map=MEASURE_COLORS,
                           labels={"drg": "DRG (10 highest volume)", "USD": "Weighted average (USD)"}), width="stretch")

# ---------------------------------------------------------------- trend + volume vs payment
l, r = st.columns(2)
with l:
    st.subheader("DRG utilization trend")
    labels = dict(zip(drg["drg"], drg["drg"] + " - " + drg["description"].str.slice(0, 40)))
    default = drg.nlargest(5, "discharges")["drg"].tolist()
    picked = st.multiselect("DRGs to plot", list(drg.sort_values("discharges", ascending=False)["drg"]), default=default,
                            format_func=labels.get)
    trend = dy[dy["drg"].isin(picked)]
    st.plotly_chart(px.line(trend, x="year", y="discharges", color="drg", markers=True,
                            labels={"discharges": "Discharges", "drg": "DRG"}), width="stretch")
with r:
    st.subheader("DRG volume vs payment")
    st.plotly_chart(px.scatter(drg, x="discharges", y="w_medicare", log_x=True, hover_data=["drg", "description"], opacity=0.6,
                               color_discrete_sequence=[BLUE],
                               labels={"discharges": "Total discharges (log scale)", "w_medicare": "Weighted avg Medicare payment (USD)"}),
                    width="stretch")

# ---------------------------------------------------------------- one DRG: map and hospital box plot
st.subheader("One DRG in detail")
one = st.selectbox("DRG", list(drg.sort_values("discharges", ascending=False)["drg"]), format_func=labels.get)
l, r = st.columns(2)
with l:
    st.markdown("**Geographic variation: discharges by state**")
    geo = query(f"""SELECT state_abbr::text AS state, SUM(discharges)::float8 AS discharges,
                           SUM(discharges * avg_medicare_payment)::float8 / NULLIF(SUM(discharges), 0) AS w_medicare
                    FROM vw_cms_details {W} AND drg_cd = %(one)s GROUP BY 1""", {**f, "one": one})
    st.plotly_chart(px.choropleth(geo, locations="state", locationmode="USA-states", color="discharges", scope="usa",
                                  hover_data={"w_medicare": ":,.2f"}, color_continuous_scale=["#E8EEF4", BLUE, NAVY],
                                  labels={"discharges": "Discharges", "w_medicare": "Avg Medicare payment"}), width="stretch")
with r:
    st.markdown("**Hospital Medicare payments for this DRG, by year**")
    hp = query(f"""SELECT report_year AS year, avg_medicare_payment::float8 AS medicare_payment
                   FROM vw_cms_details {W} AND drg_cd = %(one)s""", {**f, "one": one})
    st.plotly_chart(px.box(hp, x="year", y="medicare_payment", points=False, color_discrete_sequence=[TEAL],
                           labels={"medicare_payment": "Avg Medicare payment per hospital (USD)"}), width="stretch")
    st.caption("Each observation is one hospital's published average for this DRG and year.")

# ---------------------------------------------------------------- reference ranking
ref_year = int(dy["year"].max())
ref = dy[dy["year"] == ref_year].copy()
ref["share_pct"] = 100 * ref["discharges"] / ref["discharges"].sum()
st.subheader(f"{ref_year} reference ranking (top 10 by discharges)")
st.dataframe(ref.nlargest(10, "discharges")[["drg", "description", "discharges", "share_pct"]], hide_index=True, width="stretch",
             column_config={"drg": "DRG", "description": "Description", "discharges": st.column_config.NumberColumn("Discharges", format="%d"),
                            "share_pct": st.column_config.NumberColumn("Share of discharges %", format="%.2f")})

# ---------------------------------------------------------------- DRG detail table
st.subheader("DRG detail")
det = dy.copy()
det["share_pct"] = 100 * det["discharges"] / det.groupby("year")["discharges"].transform("sum")
det = derive(det.assign(w_charges=det["agg_charges"] / det["discharges"], w_total=det["agg_total"] / det["discharges"],
                        w_medicare=det["agg_medicare"] / det["discharges"]))
det = det.sort_values(["year", "discharges"], ascending=[False, False])[
    ["drg", "description", "year", "hospitals", "discharges", "share_pct", "w_charges", "w_total", "w_medicare", "ratio_pct", "medicare_share_pct"]]
st.dataframe(det.head(500), hide_index=True, width="stretch", column_config={
    "drg": "DRG", "description": "Description (that year)", "year": st.column_config.NumberColumn("Year", format="%d"),
    "hospitals": st.column_config.NumberColumn("Reporting hospitals", format="%d"),
    "discharges": st.column_config.NumberColumn("Discharges", format="%d"),
    "share_pct": st.column_config.NumberColumn("Utilization share %", format="%.3f"),
    "w_charges": st.column_config.NumberColumn("Avg covered charges", format="$%.2f"),
    "w_total": st.column_config.NumberColumn("Avg total payment", format="$%.2f"),
    "w_medicare": st.column_config.NumberColumn("Avg Medicare payment", format="$%.2f"),
    "ratio_pct": st.column_config.NumberColumn("Charge-to-payment ratio %", format="%.1f"),
    "medicare_share_pct": st.column_config.NumberColumn("Medicare share %", format="%.1f")})
st.caption("Showing the first 500 rows (latest year first). The download has every DRG-year.")
st.download_button("Download DRG detail (CSV)", det.to_csv(index=False), "drg_detail.csv", "text/csv")

with st.expander("Definitions and how to read this page"):
    st.markdown("""
- **Utilization share** = 100 x DRG discharges / total discharges of the same year (within the current filters).
- **Weighted averages** = SUM(discharges x average) / SUM(discharges). Charge-to-payment ratio = 100 x covered charges / total payment; Medicare share = 100 x Medicare payment / total payment.
- **Descriptions** are the exact text CMS used in each year; DRG wording and grouping change over time (for example sepsis DRGs). Grouping DRGs into clinical families needs an extra, validated mapping that this project does not include.
- **'Highest-payment DRG'** only considers DRGs with at least the minimum number of discharges chosen in the sidebar.
- A DRG's volume can change because of coding or rule changes, not only because of care patterns.
""")
