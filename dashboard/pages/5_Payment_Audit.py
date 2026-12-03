"""Page 5: Payment Audit & Anomaly Analysis.

Screens reported Medicare payments for unusual values within the same DRG and year. This is a screening
rule for further review, not evidence of fraud: unusual payments can have legitimate causes.

Method (computed in SQL, view vw_payment_anomalies / vw_payment_benchmark):
  X = ln(Medicare payment);  Z = (X - peer mean) / peer standard deviation, peers = all hospitals reporting
  the same DRG in the same year (national benchmark, fixed whatever filters are chosen here).
  Eligible: Medicare payment > 0, at least 20 discharges, group of at least 20 peers, non-zero deviation.
"""
import pandas as pd
import plotly.express as px
import plotly.graph_objects as go
import streamlit as st

from db import BLUE, GOLD, NAVY, RED, TEAL, query, sidebar_filters, usd

st.set_page_config(page_title="Payment Audit", layout="wide")
st.title("Payment Audit & Anomaly Analysis")
st.caption("Finds unusual reported Medicare payments by comparing each hospital with all hospitals reporting the "
           "same DRG in the same year. A flag is a reason to look closer, not proof of anything wrong.")

f = sidebar_filters()
with st.sidebar:
    st.subheader("Screening thresholds")
    thr = st.slider("Flag when |Z| is at least", 2.0, 5.0, 3.0, 0.5)
    min_d = st.slider("Minimum discharges", 20, 200, 20, 5,
                      help="The benchmark itself always uses observations with 20 or more discharges; "
                           "raising this only hides smaller observations.")
    min_peers = st.slider("Minimum peers in the DRG-year group", 20, 200, 20, 5)
P = dict(f, min_d=min_d, min_peers=min_peers)

# Filters on the columns that vw_payment_anomalies has (the national benchmark is unaffected by them)
W = ("WHERE report_year = ANY(%(years)s)"
     " AND (cardinality(%(states)s::text[]) = 0 OR state_abbr = ANY(%(states)s::text[]))"
     " AND (cardinality(%(ruca)s::text[]) = 0 OR ruca_code = ANY(%(ruca)s::text[]))"
     " AND (%(drg)s = '' OR drg_cd = %(drg)s)"
     " AND (%(q)s = '' OR starts_with(ccn::text, %(q)s) OR position(lower(%(q)s) in lower(provider_name)) > 0)"
     " AND discharges >= %(min_d)s AND peers >= %(min_peers)s")

# ---------------------------------------------------------------- data (3 heavy queries, cached)
with st.spinner("Scoring every eligible observation (the first load can take up to a minute; later loads are instant)..."):
    # 1) every eligible observation counted by year, state and Z-bin (0.25 wide, clamped to [-6, 5.75])
    elig = query(f"""
        SELECT report_year, state_abbr::text AS state,
               (floor(least(5.75, greatest(-6, z_score)) * 4) / 4)::float8 AS bin, COUNT(*) AS n
        FROM vw_payment_anomalies {W} GROUP BY 1, 2, 3""", P)

    # 2) observations with |Z| >= 2 (moderate and extreme); the slider picks the flagged ones from these
    rows = query(f"""
        SELECT report_year AS year, ccn::text AS ccn, provider_name, state_abbr::text AS state, drg_cd::text AS drg_cd,
               drg_desc, discharges, avg_covered_charge::float8 AS charges, avg_total_payment::float8 AS total_payment,
               avg_medicare_payment::float8 AS medicare_payment, peers, benchmark_payment::float8 AS benchmark,
               deviation_pct::float8 AS deviation_pct, z_score::float8 AS z, anomaly_class
        FROM vw_payment_anomalies {W} AND abs(z_score) >= 2 ORDER BY abs(z_score) DESC""", P)

    # 3) a 1% sample of all eligible observations for the scatter plot
    sample = query(f"""
        SELECT avg_medicare_payment::float8 AS medicare_payment, benchmark_payment::float8 AS benchmark
        FROM vw_payment_anomalies {W}
          AND mod(abs(hashtext(ccn::text || drg_cd::text || report_year::text)), 100) = 0
        LIMIT 4000""", P)

if elig.empty:
    st.warning("No eligible observations match the current filters.")
    st.stop()

flag = rows[rows["z"].abs() >= thr].copy()
flag["type"] = flag["z"].gt(0).map({True: "High payment", False: "Low payment"})
eligible = int(elig["n"].sum())

# ---------------------------------------------------------------- KPI cards
hi, lo = int((flag["z"] > 0).sum()), int((flag["z"] < 0).sum())
a, b, c, d = st.columns(4)
a.metric("Eligible observations", f"{eligible:,}")
b.metric("Flagged observations", f"{len(flag):,}")
c.metric("High-payment anomalies", f"{hi:,}")
d.metric("Low-payment anomalies", f"{lo:,}")
e, g, h = st.columns(3)
e.metric("Distinct flagged hospitals", f"{flag['ccn'].nunique():,}")
g.metric("Distinct flagged DRGs", f"{flag['drg_cd'].nunique():,}")
h.metric("Anomaly rate", f"{100 * len(flag) / eligible:.3f}%")
st.caption(f"Rule: flagged when |Z| >= {thr:g}, with at least {min_d} discharges and {min_peers} peers. "
           "Anomaly rate = flagged / eligible observations.")

# ---------------------------------------------------------------- 1. histogram + 2. donut
left, right = st.columns([2, 1])
with left:
    st.subheader("Z-score distribution")
    hist = elig.groupby("bin", as_index=False)["n"].sum()
    hist["Flagged"] = ((hist["bin"] >= thr) | (hist["bin"] + 0.25 <= -thr)).map({True: "Flagged", False: "Not flagged"})
    fig = px.bar(hist, x="bin", y="n", color="Flagged", color_discrete_map={"Flagged": RED, "Not flagged": TEAL},
                 labels={"bin": "Z-score (bin of 0.25; ends are clamped at -6 and +5.75)", "n": "Observations (log scale)"})
    fig.update_yaxes(type="log")
    fig.update_layout(bargap=0.05)
    st.plotly_chart(fig, width="stretch")
with right:
    st.subheader("High vs low flags")
    if len(flag):
        fig = px.pie(pd.DataFrame({"type": ["High payment", "Low payment"], "n": [hi, lo]}), names="type", values="n",
                     hole=0.55, color="type", color_discrete_map={"High payment": RED, "Low payment": BLUE})
        st.plotly_chart(fig, width="stretch")
    else:
        st.info("Nothing is flagged at this threshold.")

if flag.empty:
    st.info("Nothing is flagged at the current threshold and filters. Lower the Z threshold in the sidebar.")
    st.stop()

# ---------------------------------------------------------------- 3. actual vs benchmark scatter
st.subheader("Actual Medicare payment vs peer benchmark")
sc = pd.concat([
    sample.assign(Group="Sample of all eligible observations (1%)"),
    flag.head(1500)[["medicare_payment", "benchmark"]].assign(Group="Flagged (up to 1,500 largest |Z|)"),
])
fig = px.scatter(sc, x="benchmark", y="medicare_payment", color="Group", log_x=True, log_y=True, opacity=0.6,
                 color_discrete_map={"Sample of all eligible observations (1%)": "#9AA5B1",
                                     "Flagged (up to 1,500 largest |Z|)": RED},
                 labels={"benchmark": "Peer benchmark (geometric mean, USD)", "medicare_payment": "Reported Medicare payment (USD)"})
lim = [sc[["benchmark", "medicare_payment"]].min().min(), sc[["benchmark", "medicare_payment"]].max().max()]
fig.add_trace(go.Scatter(x=lim, y=lim, mode="lines", name="Payment = benchmark", line=dict(color=NAVY, dash="dash")))
st.plotly_chart(fig, width="stretch")

# ---------------------------------------------------------------- 4. hospitals with most flags + 5. DRG box plot
left, right = st.columns(2)
with left:
    st.subheader("Hospitals with the most flags")
    top = (flag.groupby(["ccn", "provider_name", "type"]).size().unstack(fill_value=0)
           .reindex(columns=["High payment", "Low payment"], fill_value=0))
    top["total"] = top.sum(axis=1)
    top = top.sort_values("total", ascending=False).head(10).reset_index()
    top["Hospital"] = top["provider_name"].str.slice(0, 34) + " (" + top["ccn"] + ")"
    fig = px.bar(top.melt(id_vars="Hospital", value_vars=["High payment", "Low payment"], var_name="Flag", value_name="Flags"),
                 x="Flags", y="Hospital", color="Flag", orientation="h",
                 color_discrete_map={"High payment": RED, "Low payment": BLUE})
    fig.update_yaxes(categoryorder="total ascending")
    st.plotly_chart(fig, width="stretch")
with right:
    st.subheader("DRG payment outliers")
    drg_top = flag.groupby("drg_cd").size().sort_values(ascending=False).head(8).index.tolist()
    st.caption("The 8 DRGs with the most flags. Box = middle half of eligible observations, whiskers = 1.5 x IQR "
               "(clipped to the data), log scale.")
    qs = query(f"""
        SELECT drg_cd::text AS drg_cd,
               percentile_cont(ARRAY[0.25, 0.5, 0.75]) WITHIN GROUP (ORDER BY avg_medicare_payment::float8) AS q,
               MIN(avg_medicare_payment)::float8 AS lo, MAX(avg_medicare_payment)::float8 AS hi
        FROM vw_payment_anomalies {W} AND drg_cd = ANY(%(drgs)s) GROUP BY 1""", dict(P, drgs=drg_top))
    fig = go.Figure()
    for r in qs.itertuples():
        q1, med, q3 = r.q
        iqr = q3 - q1
        fig.add_trace(go.Box(name=r.drg_cd, q1=[q1], median=[med], q3=[q3],
                             lowerfence=[max(r.lo, q1 - 1.5 * iqr)], upperfence=[min(r.hi, q3 + 1.5 * iqr)],
                             marker_color=TEAL, showlegend=False))
    fig.update_yaxes(type="log", title="Medicare payment (USD)")
    fig.update_xaxes(title="DRG")
    st.plotly_chart(fig, width="stretch")

# ---------------------------------------------------------------- 6. state map + 7. annual line
left, right = st.columns(2)
with left:
    st.subheader("State-wise anomaly rate")
    st_n = elig.groupby("state")["n"].sum().rename("eligible")
    st_f = flag.groupby("state").size().rename("flagged")
    sm = pd.concat([st_n, st_f], axis=1).fillna(0).reset_index()
    sm["rate"] = 100 * sm["flagged"] / sm["eligible"]
    fig = px.choropleth(sm, locations="state", locationmode="USA-states", color="rate", scope="usa",
                        hover_data={"eligible": ":,", "flagged": ":,", "rate": ":.3f"},
                        color_continuous_scale=["#FBEAEA", RED, "#6E1F1F"], labels={"rate": "Anomaly rate (%)"})
    st.plotly_chart(fig, width="stretch")
with right:
    st.subheader("Annual anomaly frequency")
    yn = elig.groupby("report_year")["n"].sum().rename("eligible")
    yf = flag.groupby(["year", "type"]).size().unstack(fill_value=0).reindex(columns=["High payment", "Low payment"], fill_value=0)
    yr = pd.concat([yn, yf], axis=1).fillna(0).reset_index().rename(columns={"index": "year", "report_year": "year"})
    yr["Anomaly rate (%)"] = 100 * (yr["High payment"] + yr["Low payment"]) / yr["eligible"]
    fig = px.line(yr.melt(id_vars="year", value_vars=["High payment", "Low payment"], var_name="Flag", value_name="Flagged observations"),
                  x="year", y="Flagged observations", color="Flag", markers=True,
                  color_discrete_map={"High payment": RED, "Low payment": BLUE})
    st.plotly_chart(fig, width="stretch")
    st.caption("Anomaly rate by year: " + ", ".join(f"{int(r.year)}: {r['Anomaly rate (%)']:.2f}%" for _, r in yr.iterrows()))

# ---------------------------------------------------------------- audit detail table + export
st.subheader("Audit detail")
show = flag[["year", "ccn", "provider_name", "state", "drg_cd", "drg_desc", "discharges", "charges", "total_payment",
             "medicare_payment", "benchmark", "deviation_pct", "z", "anomaly_class"]].rename(columns={
    "year": "Year", "ccn": "CCN", "provider_name": "Provider", "state": "State", "drg_cd": "DRG", "drg_desc": "DRG description",
    "discharges": "Discharges", "charges": "Avg covered charges", "total_payment": "Avg total payment",
    "medicare_payment": "Avg Medicare payment", "benchmark": "Peer benchmark", "deviation_pct": "Deviation vs benchmark (%)",
    "z": "Z-score", "anomaly_class": "Classification"})
st.caption(f"{len(show):,} flagged observations, sorted by |Z|; the table shows the first 1,000. The CSV has all of them.")
st.dataframe(show.head(1000), hide_index=True, width="stretch", column_config={
    "Year": st.column_config.NumberColumn(format="%d"),
    "Avg covered charges": st.column_config.NumberColumn(format="$%.2f"),
    "Avg total payment": st.column_config.NumberColumn(format="$%.2f"),
    "Avg Medicare payment": st.column_config.NumberColumn(format="$%.2f"),
    "Peer benchmark": st.column_config.NumberColumn(format="$%.2f"),
    "Deviation vs benchmark (%)": st.column_config.NumberColumn(format="%.1f"),
    "Z-score": st.column_config.NumberColumn(format="%.2f")})
st.download_button("Download flagged observations (CSV)", show.to_csv(index=False).encode("utf-8"),
                   file_name="payment_audit_flags.csv", mime="text/csv")

with st.expander("Method, limits and definitions"):
    st.markdown("""
- **Observation:** one hospital + DRG + year row of the CMS file (published averages, not individual claims).
- **Eligible:** average Medicare payment > 0, at least 20 discharges, and the DRG-year group has at least 20 such observations and non-zero spread.
- **Z-score:** `Z = (ln P - mean of ln P) / standard deviation of ln P`, computed over all eligible hospitals for that DRG and year (national peers). Working on the log scale makes the very skewed payment distribution roughly symmetric.
- **Benchmark:** the geometric mean `exp(mean of ln P)` of the peers. Deviation = 100 x (payment - benchmark) / benchmark.
- **Classes:** Z >= 3 high-payment anomaly; 2 <= Z < 3 moderately high; -2 < Z < 2 within reference range; -3 < Z <= -2 moderately low; Z <= -3 low-payment anomaly. The slider changes which observations are counted as flagged; the classification column always uses 2 and 3.
- **Filters** (state, hospital, year, ...) change which observations are shown. They never change the benchmark, which stays national.
- **Limits:** this is a statistical screening rule, not a regulatory standard. Flagged differences can reflect legitimate payment adjustments (for example teaching or disproportionate-share payments, outlier payments, or a different case mix inside the same DRG). Small hospitals are more volatile.
""")
