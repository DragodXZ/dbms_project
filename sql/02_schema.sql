-- 02_schema.sql : the 7 BCNF tables from the final ER diagram
-- Run from the project root:  psql -d cms_inpatient -f sql/02_schema.sql
-- Safe to re-run: it drops the 7 tables first (children before parents).

DROP TABLE IF EXISTS fact_ip, provider_year, drg_year, zip_year, zip, ruca, state CASCADE;

-- STATE: 51 codes (50 states + DC)
CREATE TABLE state (
    state_abbr CHAR(2) PRIMARY KEY,
    state_fips CHAR(2) NOT NULL UNIQUE            -- AK in the diagram
);

-- RUCA: 20 rural-urban commuting area codes (text, because sub-codes look like '1.1')
CREATE TABLE ruca (
    ruca_code  TEXT PRIMARY KEY,
    ruca_desc  TEXT NOT NULL
);

-- ZIP: a ZIP code belongs to exactly one state
CREATE TABLE zip (
    zip5       CHAR(5) PRIMARY KEY,
    state_abbr CHAR(2) NOT NULL REFERENCES state
);

-- ZIP_YEAR: the RUCA code of a ZIP is set per year; blank in the source -> NULL (0..1)
CREATE TABLE zip_year (
    report_year SMALLINT NOT NULL CHECK (report_year BETWEEN 2013 AND 2024),
    zip5        CHAR(5)  NOT NULL REFERENCES zip,
    ruca_code   TEXT REFERENCES ruca,
    PRIMARY KEY (report_year, zip5)
);

-- PROVIDER_YEAR: hospital details as reported in one year
CREATE TABLE provider_year (
    report_year   SMALLINT NOT NULL,
    ccn           CHAR(6)  NOT NULL,
    provider_name TEXT     NOT NULL,
    street_address TEXT    NOT NULL,
    city_name     TEXT     NOT NULL,
    zip5          CHAR(5)  NOT NULL,
    PRIMARY KEY (report_year, ccn),
    FOREIGN KEY (report_year, zip5) REFERENCES zip_year (report_year, zip5)
);

-- DRG_YEAR: DRG wording can change between years, so the description is kept per year
CREATE TABLE drg_year (
    report_year SMALLINT NOT NULL CHECK (report_year BETWEEN 2013 AND 2024),
    drg_cd      CHAR(3)  NOT NULL,
    drg_desc    TEXT     NOT NULL,
    PRIMARY KEY (report_year, drg_cd)
);

-- FACT_IP: one row per hospital, DRG and year (the CMS published row)
CREATE TABLE fact_ip (
    report_year          SMALLINT NOT NULL,
    ccn                  CHAR(6)  NOT NULL,
    drg_cd               CHAR(3)  NOT NULL,
    discharges           INTEGER  NOT NULL CHECK (discharges >= 11),   -- CMS suppresses counts of 10 or fewer
    avg_covered_charge   NUMERIC(14,6) NOT NULL,
    avg_total_payment    NUMERIC(14,6) NOT NULL,
    avg_medicare_payment NUMERIC(14,6) NOT NULL,
    PRIMARY KEY (report_year, ccn, drg_cd),
    FOREIGN KEY (report_year, ccn)    REFERENCES provider_year (report_year, ccn),
    FOREIGN KEY (report_year, drg_cd) REFERENCES drg_year (report_year, drg_cd)
);

-- Indexes for the foreign-key side and the range queries (charges / payments) used later
CREATE INDEX fact_ip_drg_idx      ON fact_ip (report_year, drg_cd);
CREATE INDEX fact_ip_charge_idx   ON fact_ip (avg_covered_charge);
CREATE INDEX fact_ip_medicare_idx ON fact_ip (avg_medicare_payment);
CREATE INDEX provider_year_zip_idx ON provider_year (report_year, zip5);
