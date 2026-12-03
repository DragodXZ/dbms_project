"""CMS Medicare Inpatient dashboard: home page. Run with:  streamlit run app.py"""
import streamlit as st

from db import query

st.set_page_config(page_title="CMS Medicare Inpatient Analytics", layout="wide")
st.title("CMS Medicare Inpatient Analytics")
st.caption("Medicare Inpatient Hospitals by Provider and Service, 2013-2024. Source: CMS. "
           "Each row is a hospital + DRG + year aggregate, so discharges are not unique patients.")

n = query("SELECT COUNT(*) AS n, SUM(discharges)::bigint AS d FROM fact_ip").iloc[0]
c1, c2 = st.columns(2)
c1.metric("Published observations", f"{int(n.n):,}")
c2.metric("Reported discharges", f"{int(n.d):,}")
st.write("Use the page list in the left sidebar. Filters on each page apply to every chart and table on it.")
