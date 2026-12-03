-- 04_views.sql : reporting views for the dashboard
-- Run from the project root:  psql -d cms_inpatient -f sql/04_views.sql
-- Only the one view the dashboard needs for now; the other views from the spec can be added here later.

-- vw_cms_details: the 7 tables joined back into one wide row per hospital + DRG + year
CREATE OR REPLACE VIEW vw_cms_details AS
SELECT f.report_year, f.ccn, py.provider_name, py.street_address, py.city_name, py.zip5,
       z.state_abbr, zy.ruca_code, r.ruca_desc, f.drg_cd, dy.drg_desc,
       f.discharges, f.avg_covered_charge, f.avg_total_payment, f.avg_medicare_payment
FROM fact_ip f
JOIN provider_year py ON py.report_year = f.report_year AND py.ccn = f.ccn
JOIN zip_year zy      ON zy.report_year = py.report_year AND zy.zip5 = py.zip5
JOIN zip z            ON z.zip5 = py.zip5
LEFT JOIN ruca r      ON r.ruca_code = zy.ruca_code
JOIN drg_year dy      ON dy.report_year = f.report_year AND dy.drg_cd = f.drg_cd;
