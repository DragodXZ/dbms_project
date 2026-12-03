-- 03_load.sql : fill the 7 tables from stg_raw (created by 01_staging.sql)
-- Run from the project root:  psql -d cms_inpatient -f sql/03_load.sql
-- Load order matters: parents first, children after.
-- To load again, re-run 02_schema.sql first (it empties the tables); running 03 twice fails on duplicate keys.

BEGIN;

INSERT INTO state
SELECT DISTINCT rndrng_prvdr_state_abrvtn, rndrng_prvdr_state_fips FROM stg_raw;

-- A blank RUCA arrives as '' (not NULL), so NULLIF turns it into a real NULL
INSERT INTO ruca
SELECT DISTINCT NULLIF(rndrng_prvdr_ruca,''), rndrng_prvdr_ruca_desc
FROM stg_raw WHERE NULLIF(rndrng_prvdr_ruca,'') IS NOT NULL;

INSERT INTO zip
SELECT DISTINCT rndrng_prvdr_zip5, rndrng_prvdr_state_abrvtn FROM stg_raw;

INSERT INTO zip_year
SELECT DISTINCT year, rndrng_prvdr_zip5, NULLIF(rndrng_prvdr_ruca,'') FROM stg_raw;

INSERT INTO provider_year
SELECT DISTINCT year, rndrng_prvdr_ccn, rndrng_prvdr_org_name, rndrng_prvdr_st, rndrng_prvdr_city, rndrng_prvdr_zip5
FROM stg_raw;

INSERT INTO drg_year
SELECT DISTINCT year, drg_cd, drg_desc FROM stg_raw;

INSERT INTO fact_ip
SELECT year, rndrng_prvdr_ccn, drg_cd, tot_dschrgs, avg_submtd_cvrd_chrg, avg_tot_pymt_amt, avg_mdcr_pymt_amt
FROM stg_raw;

COMMIT;
ANALYZE;

-- ---------------------------------------------------------------- checks
-- 1) Row counts. Expected: state 51, ruca 20, zip 3259, zip_year 34274,
--    provider_year 37435, drg_year 6646, fact_ip 2131132
SELECT 'state' AS tbl, COUNT(*) FROM state UNION ALL
SELECT 'ruca', COUNT(*) FROM ruca UNION ALL
SELECT 'zip', COUNT(*) FROM zip UNION ALL
SELECT 'zip_year', COUNT(*) FROM zip_year UNION ALL
SELECT 'provider_year', COUNT(*) FROM provider_year UNION ALL
SELECT 'drg_year', COUNT(*) FROM drg_year UNION ALL
SELECT 'fact_ip', COUNT(*) FROM fact_ip;

-- 2) Lossless join. The 7 tables joined back must equal the staging table:
--    rows = 2131132, discharges = 76776238, and both EXCEPT counts = 0.
CREATE TEMP VIEW rejoin AS
SELECT f.report_year, f.ccn, f.drg_cd, py.provider_name, py.street_address, py.city_name,
       s.state_fips, py.zip5, z.state_abbr, zy.ruca_code, r.ruca_desc, dy.drg_desc,
       f.discharges, f.avg_covered_charge, f.avg_total_payment, f.avg_medicare_payment
FROM fact_ip f
JOIN provider_year py ON py.report_year = f.report_year AND py.ccn = f.ccn
JOIN zip_year zy      ON zy.report_year = py.report_year AND zy.zip5 = py.zip5
JOIN zip z            ON z.zip5 = py.zip5
JOIN state s          ON s.state_abbr = z.state_abbr
LEFT JOIN ruca r      ON r.ruca_code = zy.ruca_code
JOIN drg_year dy      ON dy.report_year = f.report_year AND dy.drg_cd = f.drg_cd;

CREATE TEMP VIEW source_rows AS
SELECT year AS report_year, rndrng_prvdr_ccn AS ccn, drg_cd, rndrng_prvdr_org_name AS provider_name,
       rndrng_prvdr_st AS street_address, rndrng_prvdr_city AS city_name, rndrng_prvdr_state_fips AS state_fips,
       rndrng_prvdr_zip5 AS zip5, rndrng_prvdr_state_abrvtn AS state_abbr, NULLIF(rndrng_prvdr_ruca,'') AS ruca_code,
       NULLIF(rndrng_prvdr_ruca_desc,'') AS ruca_desc, drg_desc, tot_dschrgs AS discharges,
       avg_submtd_cvrd_chrg AS avg_covered_charge, avg_tot_pymt_amt AS avg_total_payment,
       avg_mdcr_pymt_amt AS avg_medicare_payment
FROM stg_raw;

SELECT COUNT(*) AS rejoin_rows, SUM(discharges) AS total_discharges FROM rejoin;
SELECT COUNT(*) AS source_minus_rejoin FROM (SELECT * FROM source_rows EXCEPT SELECT * FROM rejoin) x;
SELECT COUNT(*) AS rejoin_minus_source FROM (SELECT * FROM rejoin EXCEPT SELECT * FROM source_rows) x;
