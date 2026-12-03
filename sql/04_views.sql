-- 04_views.sql : the eight SQL reporting views used by the dashboard
-- Run from the project root:  psql -d cms_inpatient -f sql/04_views.sql
-- Safe to re-run (CREATE OR REPLACE).  Views add no base tables.
--
-- Conventions
--   * Every "weighted average" = SUM(discharges x amount) / SUM(discharges of rows where that amount is not null).
--     Averages are never averaged: we always go back to the fact rows.
--   * Ratios and differences use a common population: only rows where charges, total payment AND Medicare
--     payment are all non-null (the "complete" rows). Zero denominators give NULL (NULLIF), not an error.
--   * agg_* columns are estimates built from the published rounded averages, not exact claims totals.

-- ---------------------------------------------------------------------------------------------
-- 1. vw_cms_details: the 7 tables joined back into one wide row per hospital + DRG + year
--    (full composite joins on (report_year, ccn), (report_year, zip5), (report_year, drg_cd))
-- ---------------------------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------------------------
-- 2. vw_payment_analysis: one row per observation with payment differences and ratios
--    (a row is "complete" only if all three amounts are present)
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_payment_analysis AS
SELECT d.report_year, d.ccn, d.provider_name, d.state_abbr, d.ruca_code, d.ruca_desc,
       d.drg_cd, d.drg_desc, d.discharges,
       d.avg_covered_charge, d.avg_total_payment, d.avg_medicare_payment,
       (d.avg_covered_charge IS NOT NULL AND d.avg_total_payment IS NOT NULL
        AND d.avg_medicare_payment IS NOT NULL)                                   AS is_complete,
       d.avg_covered_charge - d.avg_total_payment                                 AS charge_payment_diff,
       100 * d.avg_covered_charge  / NULLIF(d.avg_total_payment, 0)               AS charge_payment_ratio_pct,
       100 * d.avg_medicare_payment / NULLIF(d.avg_total_payment, 0)              AS medicare_share_pct
FROM vw_cms_details d;

-- ---------------------------------------------------------------------------------------------
-- 3. vw_yearly_utilization: annual discharges, participation, weighted amounts, YoY growth
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_yearly_utilization AS
WITH y AS (
  SELECT report_year,
         count(*)                         AS observations,
         count(DISTINCT ccn)              AS hospitals,
         count(DISTINCT drg_cd)           AS drgs,
         count(DISTINCT state_abbr)       AS states,
         sum(discharges)                  AS discharges,
         sum(discharges * avg_covered_charge)     AS agg_covered_charges,
         sum(discharges * avg_total_payment)      AS agg_total_payments,
         sum(discharges * avg_medicare_payment)   AS agg_medicare_payments,
         sum(discharges) FILTER (WHERE avg_covered_charge  IS NOT NULL) AS d_charge,
         sum(discharges) FILTER (WHERE avg_total_payment   IS NOT NULL) AS d_total,
         sum(discharges) FILTER (WHERE avg_medicare_payment IS NOT NULL) AS d_medicare
  FROM vw_cms_details GROUP BY report_year)
SELECT report_year, observations, hospitals, drgs, states, discharges,
       round(discharges::numeric / hospitals, 1)                    AS avg_discharges_per_hospital,
       agg_covered_charges, agg_total_payments, agg_medicare_payments,
       agg_covered_charges   / NULLIF(d_charge, 0)                  AS wtd_avg_covered_charge,
       agg_total_payments    / NULLIF(d_total, 0)                   AS wtd_avg_total_payment,
       agg_medicare_payments / NULLIF(d_medicare, 0)                AS wtd_avg_medicare_payment,
       lag(discharges) OVER (ORDER BY report_year)                  AS prior_year_discharges,
       round(100.0 * (discharges - lag(discharges) OVER (ORDER BY report_year))
             / NULLIF(lag(discharges) OVER (ORDER BY report_year), 0), 2) AS yoy_growth_pct
FROM y;

-- ---------------------------------------------------------------------------------------------
-- 4. vw_state_summary: per state and year
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_state_summary AS
SELECT report_year, state_abbr,
       count(DISTINCT ccn)     AS hospitals,
       count(DISTINCT drg_cd)  AS drgs,
       count(*)                AS observations,
       sum(discharges)         AS discharges,
       round(sum(discharges)::numeric / count(DISTINCT ccn), 1) AS avg_discharges_per_hospital,
       sum(discharges * avg_covered_charge)    / NULLIF(sum(discharges) FILTER (WHERE avg_covered_charge   IS NOT NULL), 0) AS wtd_avg_covered_charge,
       sum(discharges * avg_total_payment)     / NULLIF(sum(discharges) FILTER (WHERE avg_total_payment    IS NOT NULL), 0) AS wtd_avg_total_payment,
       sum(discharges * avg_medicare_payment)  / NULLIF(sum(discharges) FILTER (WHERE avg_medicare_payment IS NOT NULL), 0) AS wtd_avg_medicare_payment,
       -- common population (complete rows) for difference / ratio / share
       (sum(discharges * avg_covered_charge) FILTER (WHERE is_complete) - sum(discharges * avg_total_payment) FILTER (WHERE is_complete))
         / NULLIF(sum(discharges) FILTER (WHERE is_complete), 0)                                    AS charge_payment_diff,
       100 * sum(discharges * avg_covered_charge) FILTER (WHERE is_complete)
         / NULLIF(sum(discharges * avg_total_payment) FILTER (WHERE is_complete), 0)                AS charge_payment_ratio_pct,
       100 * sum(discharges * avg_medicare_payment) FILTER (WHERE is_complete)
         / NULLIF(sum(discharges * avg_total_payment) FILTER (WHERE is_complete), 0)                AS medicare_share_pct
FROM vw_payment_analysis
GROUP BY report_year, state_abbr;

-- ---------------------------------------------------------------------------------------------
-- 5. vw_hospital_summary: per hospital and year
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_hospital_summary AS
SELECT p.report_year, p.ccn, d.provider_name, d.city_name, d.state_abbr, d.zip5, d.ruca_code, d.ruca_desc,
       p.drgs, p.discharges, p.wtd_avg_covered_charge, p.wtd_avg_total_payment, p.wtd_avg_medicare_payment,
       p.charge_payment_ratio_pct
FROM (
  SELECT report_year, ccn,
         count(*)        AS drgs,
         sum(discharges) AS discharges,
         sum(discharges * avg_covered_charge)   / NULLIF(sum(discharges) FILTER (WHERE avg_covered_charge   IS NOT NULL), 0) AS wtd_avg_covered_charge,
         sum(discharges * avg_total_payment)    / NULLIF(sum(discharges) FILTER (WHERE avg_total_payment    IS NOT NULL), 0) AS wtd_avg_total_payment,
         sum(discharges * avg_medicare_payment) / NULLIF(sum(discharges) FILTER (WHERE avg_medicare_payment IS NOT NULL), 0) AS wtd_avg_medicare_payment,
         100 * sum(discharges * avg_covered_charge) FILTER (WHERE is_complete)
             / NULLIF(sum(discharges * avg_total_payment) FILTER (WHERE is_complete), 0) AS charge_payment_ratio_pct
  FROM vw_payment_analysis GROUP BY report_year, ccn) p
JOIN LATERAL (
  SELECT provider_name, city_name, state_abbr, zip5, ruca_code, ruca_desc
  FROM vw_cms_details d
  WHERE d.report_year = p.report_year AND d.ccn = p.ccn
  LIMIT 1) d ON true;

-- ---------------------------------------------------------------------------------------------
-- 6. vw_drg_summary: per DRG and year (year-specific description from DRG_YEAR)
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_drg_summary AS
SELECT report_year, drg_cd, drg_desc,
       count(DISTINCT ccn)  AS hospitals,
       count(*)             AS observations,
       sum(discharges)      AS discharges,
       round(100.0 * sum(discharges) / sum(sum(discharges)) OVER (PARTITION BY report_year), 3) AS utilization_share_pct,
       sum(discharges * avg_covered_charge)    / NULLIF(sum(discharges) FILTER (WHERE avg_covered_charge   IS NOT NULL), 0) AS wtd_avg_covered_charge,
       sum(discharges * avg_total_payment)     / NULLIF(sum(discharges) FILTER (WHERE avg_total_payment    IS NOT NULL), 0) AS wtd_avg_total_payment,
       sum(discharges * avg_medicare_payment)  / NULLIF(sum(discharges) FILTER (WHERE avg_medicare_payment IS NOT NULL), 0) AS wtd_avg_medicare_payment,
       100 * sum(discharges * avg_covered_charge) FILTER (WHERE is_complete)
           / NULLIF(sum(discharges * avg_total_payment) FILTER (WHERE is_complete), 0)    AS charge_payment_ratio_pct,
       100 * sum(discharges * avg_medicare_payment) FILTER (WHERE is_complete)
           / NULLIF(sum(discharges * avg_total_payment) FILTER (WHERE is_complete), 0)    AS medicare_share_pct
FROM vw_payment_analysis
GROUP BY report_year, drg_cd, drg_desc;

-- ---------------------------------------------------------------------------------------------
-- 7. vw_payment_benchmark: national peer reference per DRG and year
--    Eligible observation: Medicare payment > 0 and discharges >= 20.
--    Group kept only if it has >= 20 peers and non-zero standard deviation.
--    benchmark = geometric mean = exp(mean of ln(Medicare payment)).
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_payment_benchmark AS
SELECT report_year, drg_cd,
       count(*)                                  AS peers,
       avg(ln(avg_medicare_payment))             AS mean_ln_payment,
       stddev_samp(ln(avg_medicare_payment))     AS sd_ln_payment,
       exp(avg(ln(avg_medicare_payment)))        AS benchmark_payment
FROM fact_ip
WHERE avg_medicare_payment > 0 AND discharges >= 20
GROUP BY report_year, drg_cd
HAVING count(*) >= 20 AND stddev_samp(ln(avg_medicare_payment)) > 0;

-- ---------------------------------------------------------------------------------------------
-- 8. vw_payment_anomalies: every eligible observation with its Z-score and class
--    Z = (ln(P) - peer mean) / peer sd.   Filter on anomaly_class in the dashboard.
--    The thresholds (2 and 3) are a screening rule, not a regulatory standard.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_payment_anomalies AS
SELECT d.report_year, d.ccn, d.provider_name, d.state_abbr, d.ruca_code, d.drg_cd, d.drg_desc, d.discharges,
       d.avg_covered_charge, d.avg_total_payment, d.avg_medicare_payment,
       b.peers, b.benchmark_payment,
       round((100 * (d.avg_medicare_payment - b.benchmark_payment) / b.benchmark_payment)::numeric, 1) AS deviation_pct,
       (ln(d.avg_medicare_payment) - b.mean_ln_payment) / b.sd_ln_payment                              AS z_score,
       CASE WHEN (ln(d.avg_medicare_payment) - b.mean_ln_payment) / b.sd_ln_payment >=  3 THEN 'High-payment anomaly'
            WHEN (ln(d.avg_medicare_payment) - b.mean_ln_payment) / b.sd_ln_payment >=  2 THEN 'Moderately high'
            WHEN (ln(d.avg_medicare_payment) - b.mean_ln_payment) / b.sd_ln_payment <= -3 THEN 'Low-payment anomaly'
            WHEN (ln(d.avg_medicare_payment) - b.mean_ln_payment) / b.sd_ln_payment <= -2 THEN 'Moderately low'
            ELSE 'Within reference range' END                                                          AS anomaly_class
FROM vw_cms_details d
JOIN vw_payment_benchmark b ON b.report_year = d.report_year AND b.drg_cd = d.drg_cd
WHERE d.avg_medicare_payment > 0 AND d.discharges >= 20;
