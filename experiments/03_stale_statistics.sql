-- =====================================================================
-- Experiment 3: stale optimizer statistics
-- Scenario: statistics were last collected when only 2013-2016 was loaded.
--           Then 2017-2024 (74% of the rows) is bulk-loaded and ANALYZE is NOT run.
-- We compare the planner's row estimates and plans with stale vs fresh statistics.
--
-- Everything runs on TEMP copies, so fact_ip and its real statistics are untouched.
-- (Temp tables are never touched by autovacuum, so the "stale" state stays stale.)
--
-- Run:  psql -d cms_inpatient -f experiments/03_stale_statistics.sql
-- =====================================================================
\pset pager off
SET max_parallel_workers_per_gather = 0;

CREATE OR REPLACE FUNCTION pg_temp.est_rows(q text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE j json;
BEGIN
  EXECUTE 'EXPLAIN (FORMAT JSON) ' || q INTO j;
  RETURN (j->0->'Plan'->>'Plan Rows')::bigint;
END $$;

-- 1. Build the "old" table and gather statistics on it
CREATE TEMP TABLE fs AS SELECT * FROM fact_ip WHERE report_year <= 2016;
CREATE INDEX fs_charge_idx ON fs (avg_covered_charge);
CREATE INDEX fs_year_idx   ON fs (report_year, ccn);
ANALYZE fs;

-- Thresholds taken from the OLD data's distribution (what the stale histogram "knows")
SELECT percentile_disc(0.90) WITHIN GROUP (ORDER BY avg_covered_charge) AS old_p90,
       percentile_disc(0.75) WITHIN GROUP (ORDER BY avg_covered_charge) AS old_p75,
       percentile_disc(0.50) WITHIN GROUP (ORDER BY avg_covered_charge) AS old_p50,
       max(avg_covered_charge) AS old_max
FROM fs \gset

\echo
\echo '== Stale state: what the catalog believes vs what the table now holds (after the bulk load) =='
SELECT 'rows (reltuples from last ANALYZE)' AS item, reltuples::bigint AS value FROM pg_class WHERE relname = 'fs'
UNION ALL SELECT 'distinct report_year values known to the planner',
        (SELECT CASE WHEN n_distinct > 0 THEN n_distinct::bigint ELSE NULL END FROM pg_stats WHERE tablename='fs' AND attname='report_year');

-- 2. Bulk-load 2017-2024 without ANALYZE
INSERT INTO fs SELECT * FROM fact_ip WHERE report_year > 2016;
SELECT 'rows actually in table' AS item, count(*) AS value FROM fs;

-- 3. Probes
CREATE TEMP TABLE probe (label text, predicate text);
INSERT INTO probe VALUES
  ('charge >= old p50',   format('avg_covered_charge >= %s', :old_p50)),
  ('charge >= old p75',   format('avg_covered_charge >= %s', :old_p75)),
  ('charge >= old p90',   format('avg_covered_charge >= %s', :old_p90)),
  ('charge >= $100,000',  'avg_covered_charge >= 100000'),
  ('year = 2013',         'report_year = 2013'),
  ('year = 2024',         'report_year = 2024'),
  ('year = 2024 AND charge >= $100,000', 'report_year = 2024 AND avg_covered_charge >= 100000');

CREATE TEMP TABLE res (label text, actual bigint, est_stale bigint, est_fresh bigint);
DO $$
DECLARE r record; a bigint; e bigint;
BEGIN
  FOR r IN SELECT * FROM probe LOOP
    EXECUTE format('SELECT count(*) FROM fs WHERE %s', r.predicate) INTO a;
    e := pg_temp.est_rows(format('SELECT 1 FROM fs WHERE %s', r.predicate));
    INSERT INTO res VALUES (r.label, a, e, NULL);
  END LOOP;
END $$;

-- 4. Plans while statistics are stale
SELECT predicate AS pold FROM probe WHERE label = 'charge >= old p75' \gset

\echo
\echo '== PLAN A (STALE): join of the 2024 rows to provider_year =='
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), sum(f.discharges)
FROM fs f JOIN provider_year p ON p.report_year = f.report_year AND p.ccn = f.ccn
WHERE f.report_year = 2024;

\echo
\echo '== PLAN B (STALE): range scan, charge >= old p75 (stale histogram says ~25% of rows) =='
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT sum(discharges) FROM fs WHERE :pold;

-- 5. Refresh statistics and repeat
ANALYZE fs;

UPDATE res r SET est_fresh = pg_temp.est_rows(
         format('SELECT 1 FROM fs WHERE %s', (SELECT predicate FROM probe p WHERE p.label = r.label)));

\echo
\echo '== PLAN A (FRESH): same join =='
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), sum(f.discharges)
FROM fs f JOIN provider_year p ON p.report_year = f.report_year AND p.ccn = f.ccn
WHERE f.report_year = 2024;

\echo
\echo '== PLAN B (FRESH): same range scan =='
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT sum(discharges) FROM fs WHERE :pold;

-- 6. Summary of estimate errors
\echo
\echo '== Estimated vs actual rows, stale and fresh statistics (err = estimate / actual) =='
SELECT label, actual, est_stale, est_fresh,
       round(greatest(est_stale,1)::numeric / greatest(actual,1), 3) AS err_stale,
       round(greatest(est_fresh,1)::numeric / greatest(actual,1), 3) AS err_fresh
FROM res ORDER BY actual DESC;

\echo
\echo 'Done (temp tables vanish when the session ends; fact_ip statistics were never changed).'
