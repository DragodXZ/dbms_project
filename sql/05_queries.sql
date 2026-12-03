-- 05_queries.sql : analytical queries (selection, projection, joins, aggregation, ranking,
--                  window functions, set operations, division, views, range queries)
-- Run from the project root:  psql -d cms_inpatient -f sql/05_queries.sql
-- Needs 02_schema.sql, 03_load.sql and 04_views.sql.  Read-only.
-- The relational algebra for each query is in docs/05_relational_algebra.md (same numbering).
\pset pager off

\echo '=== Q1  Top 10 DRGs by discharges, 2024 (join + group + order)'
SELECT f.drg_cd, dy.drg_desc, sum(f.discharges) AS discharges
FROM fact_ip f
JOIN drg_year dy ON dy.report_year = f.report_year AND dy.drg_cd = f.drg_cd
WHERE f.report_year = 2024
GROUP BY f.drg_cd, dy.drg_desc
ORDER BY discharges DESC
LIMIT 10;

\echo '=== Q2  States by discharge-weighted Medicare payment, 2024, only states with >= 20 hospitals (HAVING)'
SELECT z.state_abbr,
       count(DISTINCT f.ccn) AS hospitals,
       sum(f.discharges) AS discharges,
       round(sum(f.discharges * f.avg_medicare_payment) / sum(f.discharges), 2) AS wtd_avg_medicare_payment
FROM fact_ip f
JOIN provider_year py ON py.report_year = f.report_year AND py.ccn = f.ccn
JOIN zip z            ON z.zip5 = py.zip5
WHERE f.report_year = 2024
GROUP BY z.state_abbr
HAVING count(DISTINCT f.ccn) >= 20
ORDER BY wtd_avg_medicare_payment DESC
LIMIT 10;

\echo '=== Q3  Hospital-years by rural-urban class, 2024 (LEFT JOIN so a hospital with no RUCA code would still be counted)'
SELECT coalesce(r.ruca_desc, '(no RUCA code)') AS ruca_class, count(*) AS hospitals
FROM provider_year py
JOIN zip_year zy  ON zy.report_year = py.report_year AND zy.zip5 = py.zip5
LEFT JOIN ruca r  ON r.ruca_code = zy.ruca_code
WHERE py.report_year = 2024
GROUP BY r.ruca_desc
ORDER BY hospitals DESC;

\echo '=== Q4  Annual discharges and year-over-year growth (window function lag, via view)'
SELECT report_year, discharges, prior_year_discharges, yoy_growth_pct
FROM vw_yearly_utilization
ORDER BY report_year;

\echo '=== Q5  Top 3 hospitals by discharges in each of the 5 largest states, 2024 (RANK window)'
WITH h AS (
  SELECT state_abbr, ccn, provider_name, discharges,
         rank() OVER (PARTITION BY state_abbr ORDER BY discharges DESC) AS state_rank,
         sum(discharges) OVER (PARTITION BY state_abbr) AS state_discharges
  FROM vw_hospital_summary WHERE report_year = 2024)
SELECT state_abbr, state_rank, ccn, provider_name, discharges
FROM h
WHERE state_rank <= 3
  AND state_abbr IN (SELECT state_abbr FROM h GROUP BY state_abbr, state_discharges ORDER BY state_discharges DESC LIMIT 5)
ORDER BY state_discharges DESC, state_abbr, state_rank;

\echo '=== Q6  Hospitals that reported in ALL 12 years (relational division via GROUP BY / HAVING)'
SELECT count(*) AS hospitals_in_every_year
FROM (SELECT ccn FROM provider_year GROUP BY ccn
      HAVING count(DISTINCT report_year) = (SELECT count(DISTINCT report_year) FROM drg_year)) t;

\echo '=== Q7  Hospitals that reported in 2023 but not in 2024 (anti-join / EXCEPT)'
SELECT ccn FROM provider_year WHERE report_year = 2023
EXCEPT
SELECT ccn FROM provider_year WHERE report_year = 2024
ORDER BY ccn
LIMIT 10;
SELECT count(*) AS dropped_between_2023_and_2024 FROM (
  SELECT ccn FROM provider_year WHERE report_year = 2023
  EXCEPT SELECT ccn FROM provider_year WHERE report_year = 2024) t;

\echo '=== Q8  Largest Medicare payment increases 2023->2024 for DRG 871 (self-join of FACT_IP, >= 50 discharges both years)'
SELECT a.ccn, py.provider_name, a.discharges AS discharges_2023, b.discharges AS discharges_2024,
       round(a.avg_medicare_payment, 2) AS pay_2023, round(b.avg_medicare_payment, 2) AS pay_2024,
       round(100 * (b.avg_medicare_payment - a.avg_medicare_payment) / a.avg_medicare_payment, 1) AS change_pct
FROM fact_ip a
JOIN fact_ip b        ON b.ccn = a.ccn AND b.drg_cd = a.drg_cd AND b.report_year = 2024
JOIN provider_year py ON py.report_year = 2024 AND py.ccn = b.ccn
WHERE a.report_year = 2023 AND a.drg_cd = '871'
  AND a.discharges >= 50 AND b.discharges >= 50
ORDER BY change_pct DESC
LIMIT 10;

\echo '=== Q9  Ten most extreme high-payment anomalies, 2024 (view with Z-scores)'
SELECT ccn, provider_name, state_abbr, drg_cd, discharges,
       round(avg_medicare_payment, 2) AS medicare_payment, round(benchmark_payment, 2) AS peer_benchmark,
       deviation_pct, round(z_score::numeric, 2) AS z
FROM vw_payment_anomalies
WHERE report_year = 2024 AND anomaly_class = 'High-payment anomaly'
ORDER BY z_score DESC
LIMIT 10;

\echo '=== Q10 Range query: very high charges but low Medicare payment, 2024 (optimizer focus)'
SELECT count(*) AS observations, sum(discharges) AS discharges
FROM fact_ip
WHERE report_year = 2024
  AND avg_covered_charge >= 500000
  AND avg_medicare_payment <= 20000;

\echo '=== Q11 Hospitals whose weighted Medicare payment is above the national figure, 2024 (subquery on a view)'
SELECT count(*) AS hospitals_above_national,
       (SELECT count(*) FROM vw_hospital_summary WHERE report_year = 2024) AS hospitals_total
FROM vw_hospital_summary h
WHERE h.report_year = 2024
  AND h.wtd_avg_medicare_payment > (SELECT wtd_avg_medicare_payment FROM vw_yearly_utilization WHERE report_year = 2024);

\echo '=== Q12 Running total of discharges and 3-year moving average (window frame)'
SELECT report_year, discharges,
       sum(discharges) OVER (ORDER BY report_year) AS cumulative_discharges,
       round(avg(discharges) OVER (ORDER BY report_year ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)) AS moving_avg_3y
FROM vw_yearly_utilization
ORDER BY report_year;

\echo '=== Q13 Discharges of the five largest DRGs by year (conditional aggregation / pivot)'
SELECT report_year,
       sum(discharges) FILTER (WHERE drg_cd = '871') AS drg_871,
       sum(discharges) FILTER (WHERE drg_cd = '291') AS drg_291,
       sum(discharges) FILTER (WHERE drg_cd = '177') AS drg_177,
       sum(discharges) FILTER (WHERE drg_cd = '193') AS drg_193,
       sum(discharges) FILTER (WHERE drg_cd = '872') AS drg_872
FROM fact_ip
GROUP BY report_year
ORDER BY report_year;

\echo '=== Q14 Data-quality check: ZIP-years with no RUCA code (NULL handling)'
SELECT zy.report_year, count(*) AS zip_years_without_ruca
FROM zip_year zy
WHERE zy.ruca_code IS NULL
GROUP BY zy.report_year
ORDER BY zy.report_year;
