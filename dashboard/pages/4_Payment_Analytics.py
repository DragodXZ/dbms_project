"""Page 4: Payment Analytics (primary page). Compares covered charges, total payments and Medicare payments."""
import plotly.express as px
import streamlit as st

from db import (AGG, BLUE, GOLD, MEASURE_COLORS, RED, RUCA_GROUP_SQL, TEAL, big, derive, query,
                sidebar_filters, usd, where)

st.set_page_config(page_title="Payment Analytics", layout="wide")
st.title("Payment Analytics")
st.caption("Compares what hospitals charged, what was paid in total, and what Medicare paid. "
           "All averages are discharge-weighted. Charges are not payments.")

f = sidebar_filters()
W = where()
W_ALL_YEARS = where(skip_years=True)  # trends show every year, whatever the year filter says

# ---------------------------------------------------------------- KPI cards
tot = query(f"SELECT {AGG} FROM vw_cms_details {W}", f)
if not tot.iloc[0]["observations"]:
    st.warning("No rows match the current filters.")
    st.stop()
t = derive(tot).iloc[0]

a, b, c = st.columns(3)
a.metric("Weighted avg covered charges", usd(t.w_charges))
b.metric("Weighted avg total payment", usd(t.w_total))
c.metric("Weighted avg Medicare payment", usd(t.w_medicare))
d, e, g = st.columns(3)
d.metric("Charge-to-payment difference", usd(t["diff"]))
e.metric("Charge-to-payment ratio", f"{t.ratio_pct / 100:.2f}x ({t.ratio_pct:,.2f}%)")
g.metric("Medicare payment share", f"{t.medicare_share_pct:.2f}%")
h, i, j = st.columns(3)
h.metric("Estimated aggregate covered charges", big(t.agg_charges))
i.metric("Estimated aggregate total payments", big(t.agg_total))
j.metric("Estimated aggregate Medicare payments", big(t.agg_medicare))
st.caption(f"Coverage: {int(t.observations):,} published observations, {int(t.discharges):,} discharges. "
           "All three amounts are present in every row, so each ratio uses the same set of observations.")

MEAS = {"w_charges": "Covered charges", "w_total": "Total payment", "w_medicare": "Medicare payment"}


def long(df, key):
    return df.melt(id_vars=key, value_vars=list(MEAS), var_name="Measure", value_name="USD").replace({"Measure": MEAS})


# ---------------------------------------------------------------- 1. clustered comparison
st.subheader("Charges vs total and Medicare payments")
dim = st.radio("Compare by", ["State (top 12)", "Year", "RUCA group", "DRG (top 10)", "Hospital (top 10)"], horizontal=True)
GROUP = {
    "State (top 12)": ("state_abbr::text", "LIMIT 12"),
    "Year": ("report_year::text", ""),
    "RUCA group": (RUCA_GROUP_SQL, ""),
    "DRG (top 10)": ("drg_cd::text", "LIMIT 10"),
    "Hospital (top 10)": ("ccn::text", "LIMIT 10"),
}[dim]
order = "k" if dim == "Year" else "discharges DESC"
cmp_df = query(f"SELECT {GROUP[0]} AS k, {AGG} FROM vw_cms_details {W} GROUP BY 1 ORDER BY {order} {GROUP[1]}", f)
fig = px.bar(long(cmp_df, "k"), x="k", y="USD", color="Measure", barmode="group", color_discrete_map=MEASURE_COLORS,
             labels={"k": dim.split(" (")[0], "USD": "Average per discharge (USD)"})
st.plotly_chart(fig, width="stretch")

# ---------------------------------------------------------------- 2. annual trends + 3. state map
left, right = st.columns(2)
with left:
    st.subheader("Annual payment trends")
    yr = query(f"SELECT report_year AS year, {AGG} FROM vw_cms_details {W_ALL_YEARS} GROUP BY 1 ORDER BY 1", f)
    fig = px.line(long(yr, "year"), x="year", y="USD", color="Measure", markers=True, color_discrete_map=MEASURE_COLORS,
                  labels={"USD": "Average per discharge (USD)"})
    st.plotly_chart(fig, width="stretch")
st_df = derive(query(f"SELECT state_abbr::text AS state, {AGG} FROM vw_cms_details {W} GROUP BY 1", f))
with right:
    st.subheader("Medicare payment by state")
    fig = px.choropleth(st_df, locations="state", locationmode="USA-states", color="w_medicare", scope="usa",
                        color_continuous_scale=["#E3F1F2", TEAL, "#0F4A4D"], labels={"w_medicare": "Avg Medicare payment"})
    st.plotly_chart(fig, width="stretch")

# ---------------------------------------------------------------- 4. bubble scatter
st.subheader("Hospital covered charges vs Medicare payment")
c1, c2 = st.columns(2)
unit = c1.radio("Each bubble is a", ["Hospital", "Hospital-DRG observation (sample of about 4,000)"], horizontal=True)
colour_by = c2.radio("Colour by", ["RUCA group", "State"], horizontal=True)
HOSP_SQL = f"""
    SELECT ccn::text AS ccn, (array_agg(provider_name ORDER BY report_year DESC))[1] AS hospital,
           (array_agg(state_abbr ORDER BY report_year DESC))[1]::text AS state,
           (array_agg({RUCA_GROUP_SQL} ORDER BY report_year DESC))[1] AS "RUCA group", {AGG}
    FROM vw_cms_details {W} GROUP BY ccn"""
hosp = derive(query(HOSP_SQL, f))
if unit == "Hospital":
    pts, hover = hosp, ["ccn", "hospital", "state", "discharges", "w_charges", "w_total", "w_medicare"]
else:
    pts = query(f"""SELECT ccn::text AS ccn, provider_name AS hospital, state_abbr::text AS state, drg_cd::text AS drg,
                           report_year AS year, {RUCA_GROUP_SQL} AS "RUCA group", discharges::float8 AS discharges,
                           avg_covered_charge::float8 AS w_charges, avg_total_payment::float8 AS w_total,
                           avg_medicare_payment::float8 AS w_medicare
                    FROM vw_cms_details {W} AND abs(hashtext(ccn::text || drg_cd::text || report_year::text)) % 500 = 0""", f)
    hover = ["ccn", "hospital", "state", "drg", "year", "discharges", "w_charges", "w_total", "w_medicare"]
fig = px.scatter(pts, x="w_charges", y="w_medicare", size="discharges", size_max=28,
                 color="RUCA group" if colour_by == "RUCA group" else "state", hover_data=hover, opacity=0.65,
                 labels={"w_charges": "Weighted avg covered charges (USD)", "w_medicare": "Weighted avg Medicare payment (USD)"})
st.plotly_chart(fig, width="stretch")

# ---------------------------------------------------------------- 5/6. rankings
st.subheader("Rankings")
min_dis = st.slider("Minimum total discharges for a ranking (keeps tiny samples out)", 0, 5000, 100, step=50)
r1, r2, r3 = st.columns(3)
big_h = hosp[hosp["discharges"] >= min_dis]
with r1:
    top = big_h.nlargest(10, "w_charges").sort_values("w_charges")
    st.markdown("**Top 10 hospitals by average covered charges**")
    st.plotly_chart(px.bar(top, x="w_charges", y="hospital", orientation="h", color_discrete_sequence=[GOLD],
                           labels={"w_charges": "USD per discharge", "hospital": ""}), width="stretch")
with r2:
    top = big_h.nlargest(10, "w_total").sort_values("w_total")
    st.markdown("**Top 10 hospitals by average total payment**")
    st.plotly_chart(px.bar(top, x="w_total", y="hospital", orientation="h", color_discrete_sequence=[BLUE],
                           labels={"w_total": "USD per discharge", "hospital": ""}), width="stretch")
drg = derive(query(f"""SELECT drg_cd::text AS drg, (array_agg(drg_desc ORDER BY report_year DESC))[1] AS description, {AGG}
                       FROM vw_cms_details {W} GROUP BY drg_cd HAVING SUM(discharges) >= %(min)s""", {**f, "min": min_dis}))
with r3:
    top = drg.nlargest(10, "w_medicare").sort_values("w_medicare")
    st.markdown("**Top 10 DRGs by Medicare payment**")
    st.plotly_chart(px.bar(top, x="w_medicare", y="drg", orientation="h", hover_data=["description"], color_discrete_sequence=[TEAL],
                           labels={"w_medicare": "USD per discharge", "drg": "DRG"}), width="stretch")

# ---------------------------------------------------------------- 7. gap, ratio, share
g1, g2, g3 = st.columns(3)
with g1:
    st.markdown("**Charge-to-payment gap by state (top 15)**")
    top = st_df.nlargest(15, "diff").sort_values("diff")
    st.plotly_chart(px.bar(top, x="diff", y="state", orientation="h", color_discrete_sequence=[GOLD],
                           labels={"diff": "Charges minus total payment (USD)", "state": ""}), width="stretch")
with g2:
    st.markdown("**Charge-to-payment ratio by DRG (top 10)**")
    top = drg.nlargest(10, "ratio_pct").sort_values("ratio_pct")
    st.plotly_chart(px.bar(top, x="ratio_pct", y="drg", orientation="h", hover_data=["description"], color_discrete_sequence=[RED],
                           labels={"ratio_pct": "Charges as % of total payment", "drg": "DRG"}), width="stretch")
with g3:
    st.markdown("**Medicare payment share by state (top 15)**")
    top = st_df.nlargest(15, "medicare_share_pct").sort_values("medicare_share_pct")
    st.plotly_chart(px.bar(top, x="medicare_share_pct", y="state", orientation="h", color_discrete_sequence=[TEAL],
                           labels={"medicare_share_pct": "Medicare % of total payment", "state": ""}), width="stretch")

# ---------------------------------------------------------------- 8. distribution and volume
st.subheader("Payment distribution and volume vs payment")
top8 = drg.nlargest(8, "discharges")["drg"].tolist()
b1, b2 = st.columns(2)
with b1:
    st.markdown("**Medicare payment per discharge across hospitals (8 highest-volume DRGs)**")
    rows = query(f"SELECT drg_cd::text AS drg, avg_medicare_payment::float8 AS medicare_payment FROM vw_cms_details {W} AND drg_cd = ANY(%(top)s)",
                 {**f, "top": top8})
    st.plotly_chart(px.box(rows, x="drg", y="medicare_payment", points=False, color_discrete_sequence=[TEAL],
                           labels={"medicare_payment": "Avg Medicare payment (USD)", "drg": "DRG"}), width="stretch")
with b2:
    st.markdown("**DRG volume vs average Medicare payment**")
    st.plotly_chart(px.scatter(drg, x="discharges", y="w_medicare", log_x=True, hover_data=["drg", "description"], opacity=0.6,
                               color_discrete_sequence=[BLUE],
                               labels={"discharges": "Total discharges (log scale)", "w_medicare": "Weighted avg Medicare payment (USD)"}),
                    width="stretch")

# ---------------------------------------------------------------- hospital table, export, drill-down
st.subheader("Hospital detail")
table = hosp.sort_values("discharges", ascending=False)[
    ["ccn", "hospital", "state", "discharges", "w_charges", "w_total", "w_medicare", "diff", "ratio_pct", "medicare_share_pct"]]
st.dataframe(table.head(200), width="stretch", hide_index=True,
             column_config={"w_charges": st.column_config.NumberColumn("Avg covered charges", format="$%.2f"),
                            "w_total": st.column_config.NumberColumn("Avg total payment", format="$%.2f"),
                            "w_medicare": st.column_config.NumberColumn("Avg Medicare payment", format="$%.2f"),
                            "diff": st.column_config.NumberColumn("Charges - payment", format="$%.2f"),
                            "ratio_pct": st.column_config.NumberColumn("Ratio %", format="%.1f"),
                            "medicare_share_pct": st.column_config.NumberColumn("Medicare share %", format="%.1f"),
                            "discharges": st.column_config.NumberColumn("Discharges", format="%d")})
st.caption("Showing the 200 hospitals with the most discharges; the download has every hospital that matches the filters.")
st.download_button("Download hospitals (CSV)", table.to_csv(index=False), "hospital_payments.csv", "text/csv")

choices = dict(zip(table["ccn"], table["ccn"] + " - " + table["hospital"]))
pick = st.selectbox("Drill down into a hospital's DRGs", [""] + list(choices.keys())[:200],
                    format_func=lambda x: "Choose a hospital" if x == "" else choices[x])
if pick:
    det = query(f"""SELECT report_year AS year, drg_cd::text AS drg, drg_desc AS description, discharges,
                           avg_covered_charge::float8 AS avg_covered_charge, avg_total_payment::float8 AS avg_total_payment,
                           avg_medicare_payment::float8 AS avg_medicare_payment
                    FROM vw_cms_details {W} AND ccn = %(ccn)s ORDER BY report_year DESC, discharges DESC""", {**f, "ccn": pick})
    st.dataframe(det, width="stretch", hide_index=True)
    st.download_button("Download this hospital's DRGs (CSV)", det.to_csv(index=False), f"{pick}_drgs.csv", "text/csv")

with st.expander("Definitions and how to read this page"):
    st.markdown("""
- **Charge-to-payment difference** = weighted average covered charges - weighted average total payment.
- **Charge-to-payment ratio (%)** = 100 x weighted average covered charges / weighted average total payment.
- **Medicare share (%)** = 100 x weighted average Medicare payment / weighted average total payment.
- **Weighted average** = SUM(discharges x average) / SUM(discharges). Aggregate amounts are estimates built from CMS's rounded averages, not exact claims totals.
- Charges are not actual payments. The difference is not a hospital's profit, loss or unpaid balance.
- Medicare share compares reported payments; it is not the share of a hospital's total revenue.
- Rankings are per-discharge averages. Use the same DRG and year when comparing hospitals.
""")
