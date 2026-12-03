-- sql/01_staging.sql
-- Loads all 12 yearly CMS files (2013-2024) into one flat staging table, stg_raw.
-- Run from the PROJECT ROOT folder:   psql -d cms_inpatient -f sql/01_staging.sql
-- Expects each year's CSV at: data/raw/<year>/Medicare_IP_Hospitals_by_Provider_and_Service_<year>.csv
-- Note: 2019-2023 files are Windows-1252 encoded (not UTF-8), so they are loaded with ENCODING 'WIN1252'.

\set ON_ERROR_STOP on

DROP TABLE IF EXISTS stg_raw;
DROP TABLE IF EXISTS stg_one_year;

-- Holds one file at a time, exactly as the CSV columns appear (same order as the file header).
CREATE TABLE stg_one_year (
    rndrng_prvdr_ccn          CHAR(6),
    rndrng_prvdr_org_name     TEXT,
    rndrng_prvdr_city         TEXT,
    rndrng_prvdr_st           TEXT,
    rndrng_prvdr_state_fips   CHAR(2),
    rndrng_prvdr_zip5         CHAR(5),
    rndrng_prvdr_state_abrvtn CHAR(2),
    rndrng_prvdr_ruca         TEXT,      -- text: values like '1', '1.1', '10.3', or blank
    rndrng_prvdr_ruca_desc    TEXT,
    drg_cd                    CHAR(3),
    drg_desc                  TEXT,
    tot_dschrgs               INTEGER,
    avg_submtd_cvrd_chrg      NUMERIC(14,6),
    avg_tot_pymt_amt          NUMERIC(14,6),
    avg_mdcr_pymt_amt         NUMERIC(14,6)
);

-- The combined table: the same 15 columns plus the data year.
CREATE TABLE stg_raw (LIKE stg_one_year, year SMALLINT NOT NULL);

-- 2013
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2013/Medicare_IP_Hospitals_by_Provider_and_Service_2013.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2013 FROM stg_one_year;
-- 2014
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2014/Medicare_IP_Hospitals_by_Provider_and_Service_2014.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2014 FROM stg_one_year;
-- 2015
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2015/Medicare_IP_Hospitals_by_Provider_and_Service_2015.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2015 FROM stg_one_year;
-- 2016
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2016/Medicare_IP_Hospitals_by_Provider_and_Service_2016.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2016 FROM stg_one_year;
-- 2017
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2017/Medicare_IP_Hospitals_by_Provider_and_Service_2017.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2017 FROM stg_one_year;
-- 2018
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2018/Medicare_IP_Hospitals_by_Provider_and_Service_2018.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2018 FROM stg_one_year;
-- 2019
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2019/Medicare_IP_Hospitals_by_Provider_and_Service_2019.csv' WITH (FORMAT csv, HEADER true, ENCODING 'WIN1252')
INSERT INTO stg_raw SELECT *, 2019 FROM stg_one_year;
-- 2020
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2020/Medicare_IP_Hospitals_by_Provider_and_Service_2020.csv' WITH (FORMAT csv, HEADER true, ENCODING 'WIN1252')
INSERT INTO stg_raw SELECT *, 2020 FROM stg_one_year;
-- 2021
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2021/Medicare_IP_Hospitals_by_Provider_and_Service_2021.csv' WITH (FORMAT csv, HEADER true, ENCODING 'WIN1252')
INSERT INTO stg_raw SELECT *, 2021 FROM stg_one_year;
-- 2022
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2022/Medicare_IP_Hospitals_by_Provider_and_Service_2022.csv' WITH (FORMAT csv, HEADER true, ENCODING 'WIN1252')
INSERT INTO stg_raw SELECT *, 2022 FROM stg_one_year;
-- 2023
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2023/Medicare_IP_Hospitals_by_Provider_and_Service_2023.csv' WITH (FORMAT csv, HEADER true, ENCODING 'WIN1252')
INSERT INTO stg_raw SELECT *, 2023 FROM stg_one_year;
-- 2024
TRUNCATE stg_one_year;
\copy stg_one_year FROM 'data/raw/2024/Medicare_IP_Hospitals_by_Provider_and_Service_2024.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
INSERT INTO stg_raw SELECT *, 2024 FROM stg_one_year;

DROP TABLE stg_one_year;

-- ---- Checks: compare with the expected numbers below ----
-- Expected rows per year: 2013 207896 | 2014 202683 | 2015 199807 | 2016 196460 | 2017 196086 | 2018 192069
--                         2019 187719 | 2020 158375 | 2021 151989 | 2022 145742 | 2023 146427 | 2024 145879
-- Expected total: 2131132
SELECT year, COUNT(*) AS row_count FROM stg_raw GROUP BY year ORDER BY year;
SELECT COUNT(*) AS total_rows FROM stg_raw;
