-- =====================================================================
-- Experiment 2: how histogram resolution and histogram type change
--               row estimates for range predicates
-- Column under test: fact_ip.avg_covered_charge (2,131,132 rows, heavily skewed)
--
-- Part A  equi-depth histogram at default_statistics_target = 10, 100, 1000, 10000
--         (PostgreSQL's histogram is equi-depth: every bucket holds ~the same
--          number of rows, so bucket count = statistics target)
-- Part B  a hand-built equi-width histogram with 100 buckets, for comparison
-- Part C  cost of the finer histograms (ANALYZE time, size of pg_stats entry)
--
-- Run:  psql -d cms_inpatient -f experiments/02_histograms.sql
-- Changes: only the statistics target on one column (reset to default at the end).
-- =====================================================================
\pset pager off
\timing off
SET max_parallel_workers_per_gather = 0;

-- Helper: planner's estimated row count for a query (from EXPLAIN, no execution)
CREATE OR REPLACE FUNCTION pg_temp.est_rows(q text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE j json;
BEGIN
  EXECUTE 'EXPLAIN (FORMAT JSON) ' || q INTO j;
  RETURN (j->0->'Plan'->>'Plan Rows')::bigint;
END $$;

-- Test predicates: "avg_covered_charge >= t" for tail thresholds, plus two narrow bands
DROP TABLE IF EXISTS pg_temp.probe;
CREATE TEMP TABLE probe AS
SELECT label, lo, hi FROM (
  SELECT 'top 50%'   AS label, percentile_disc(0.50)   WITHIN GROUP (ORDER BY avg_covered_charge) AS lo, NULL::numeric AS hi FROM fact_ip UNION ALL
  SELECT 'top 10%',            percentile_disc(0.90)   WITHIN GROUP (ORDER BY avg_covered_charge), NULL FROM fact_ip UNION ALL
  SELECT 'top 1%',             percentile_disc(0.99)   WITHIN GROUP (ORDER BY avg_covered_charge), NULL FROM fact_ip UNION ALL
  SELECT 'top 0.1%',           percentile_disc(0.999)  WITHIN GROUP (ORDER BY avg_covered_charge), NULL FROM fact_ip UNION ALL
  SELECT 'top 0.01%',          percentile_disc(0.9999) WITHIN GROUP (ORDER BY avg_covered_charge), NULL FROM fact_ip UNION ALL
  SELECT 'band p40-p41',       percentile_disc(0.40)   WITHIN GROUP (ORDER BY avg_covered_charge),
                               percentile_disc(0.41)   WITHIN GROUP (ORDER BY avg_covered_charge) FROM fact_ip UNION ALL
  SELECT 'band p99.0-p99.1',   percentile_disc(0.990)  WITHIN GROUP (ORDER BY avg_covered_charge),
                               percentile_disc(0.991)  WITHIN GROUP (ORDER BY avg_covered_charge) FROM fact_ip
) s;

-- Actual row counts (ground truth)
CREATE TEMP TABLE truth AS
SELECT p.label, p.lo, p.hi,
       (SELECT count(*) FROM fact_ip f
         WHERE f.avg_covered_charge >= p.lo
           AND (p.hi IS NULL OR f.avg_covered_charge < p.hi)) AS actual
FROM probe p;

\echo
\echo '== Ground truth =='
SELECT label, round(lo,2) AS lo, round(hi,2) AS hi, actual FROM truth ORDER BY actual DESC;

-- ---------------------------------------------------------------------
-- Part A: equi-depth at different statistics targets
-- ---------------------------------------------------------------------
CREATE TEMP TABLE partA (stat_target int, label text, actual bigint, estimate bigint,
                         err_factor numeric, analyze_ms numeric, hist_buckets int, stats_bytes int);

DO $$
DECLARE
  t int; r record; t0 timestamp; ms numeric; est bigint; hb int; sb int;
BEGIN
  FOREACH t IN ARRAY ARRAY[10, 100, 1000, 10000] LOOP
    EXECUTE format('ALTER TABLE fact_ip ALTER COLUMN avg_covered_charge SET STATISTICS %s', t);
    t0 := clock_timestamp();
    ANALYZE fact_ip (avg_covered_charge);
    ms := extract(epoch FROM clock_timestamp() - t0) * 1000;
    SELECT coalesce(array_length(histogram_bounds::text::numeric[],1) - 1, 0),
           pg_column_size(s.*)::int
      INTO hb, sb
      FROM pg_stats s
     WHERE tablename = 'fact_ip' AND attname = 'avg_covered_charge';
    FOR r IN SELECT * FROM truth LOOP
      est := pg_temp.est_rows(format(
        'SELECT 1 FROM fact_ip WHERE avg_covered_charge >= %s %s',
        r.lo, CASE WHEN r.hi IS NULL THEN '' ELSE format('AND avg_covered_charge < %s', r.hi) END));
      INSERT INTO partA VALUES (t, r.label, r.actual, est,
        greatest(est::numeric, 1) / greatest(r.actual, 1), ms, hb, sb);
    END LOOP;
  END LOOP;
END $$;

\echo
\echo '== Part A: estimated vs actual rows by statistics target (equi-depth) =='
\echo '   err = estimate / actual  (>1 over-estimate, <1 under-estimate)'
SELECT label, actual,
       max(estimate) FILTER (WHERE stat_target = 10)    AS est_10,
       max(estimate) FILTER (WHERE stat_target = 100)   AS est_100,
       max(estimate) FILTER (WHERE stat_target = 1000)  AS est_1000,
       max(estimate) FILTER (WHERE stat_target = 10000) AS est_10000
FROM partA GROUP BY label, actual ORDER BY actual DESC;

SELECT label,
       round(max(err_factor) FILTER (WHERE stat_target = 10),2)    AS err_10,
       round(max(err_factor) FILTER (WHERE stat_target = 100),2)   AS err_100,
       round(max(err_factor) FILTER (WHERE stat_target = 1000),2)  AS err_1000,
       round(max(err_factor) FILTER (WHERE stat_target = 10000),2) AS err_10000
FROM partA GROUP BY label, actual ORDER BY actual DESC;

\echo
\echo '== Part C: cost of finer histograms =='
SELECT DISTINCT stat_target, hist_buckets, round(analyze_ms) AS analyze_ms, stats_bytes
FROM partA ORDER BY stat_target;

-- ---------------------------------------------------------------------
-- Part B: hand-built EQUI-WIDTH histogram, 100 buckets over [min, max]
-- estimate(>= t) = rows in buckets above t's bucket + the covered fraction of t's bucket
-- (linear interpolation inside a bucket, same assumption PostgreSQL makes)
-- ---------------------------------------------------------------------
CREATE TEMP TABLE ew AS
WITH r AS (SELECT min(avg_covered_charge) AS mn, max(avg_covered_charge) AS mx FROM fact_ip)
SELECT b.bkt, r.mn + (b.bkt-1) * (r.mx - r.mn) / 100.0 AS b_lo,
              r.mn +  b.bkt    * (r.mx - r.mn) / 100.0 AS b_hi,
       count(*) AS n
FROM fact_ip f CROSS JOIN r
CROSS JOIN LATERAL (SELECT least(100, width_bucket(f.avg_covered_charge, r.mn, r.mx + 1e-9, 100)) AS bkt) b
GROUP BY b.bkt, r.mn, r.mx;

\echo
\echo '== Part B: how the 100 equal-width buckets fill (skew) =='
SELECT count(*) FILTER (WHERE n > 0) AS non_empty_buckets,
       max(n) AS biggest_bucket_rows,
       round(100.0 * max(n) / sum(n), 1) AS biggest_bucket_pct,
       (SELECT n FROM ew WHERE bkt = 1) AS bucket1_rows
FROM ew;

CREATE TEMP TABLE partB AS
SELECT t.label, t.actual,
  round(
    coalesce((SELECT sum(n) FROM ew WHERE b_lo >= t.lo), 0)
    + coalesce((SELECT n * (b_hi - t.lo) / (b_hi - b_lo) FROM ew WHERE t.lo >= b_lo AND t.lo < b_hi), 0)
    - CASE WHEN t.hi IS NULL THEN 0 ELSE
        coalesce((SELECT sum(n) FROM ew WHERE b_lo >= t.hi), 0)
        + coalesce((SELECT n * (b_hi - t.hi) / (b_hi - b_lo) FROM ew WHERE t.hi >= b_lo AND t.hi < b_hi), 0)
      END
  )::bigint AS est_equiwidth
FROM truth t;

\echo
\echo '== Equi-width (100 buckets) vs equi-depth (100 buckets, default) =='
SELECT b.label, b.actual,
       b.est_equiwidth,
       a.estimate AS est_equidepth_100,
       round(greatest(b.est_equiwidth,1)::numeric / greatest(b.actual,1), 2) AS err_equiwidth,
       round(a.err_factor, 2) AS err_equidepth
FROM partB b JOIN partA a ON a.label = b.label AND a.stat_target = 100
ORDER BY b.actual DESC;

-- ---------------------------------------------------------------------
-- Does a better estimate change the plan?  Top 0.1% query that also reads discharges
-- ---------------------------------------------------------------------
\echo
\echo '== Plan choice for  SELECT sum(discharges) ... charge >= top-0.1% threshold =='
SELECT lo AS thr FROM probe WHERE label = 'top 0.1%' \gset
DO $$ BEGIN
  EXECUTE 'ALTER TABLE fact_ip ALTER COLUMN avg_covered_charge SET STATISTICS 10';
  ANALYZE fact_ip (avg_covered_charge);
END $$;
\echo '-- target 10'
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, COSTS ON)
SELECT sum(discharges) FROM fact_ip WHERE avg_covered_charge >= :thr;
ALTER TABLE fact_ip ALTER COLUMN avg_covered_charge SET STATISTICS 10000;
ANALYZE fact_ip (avg_covered_charge);
\echo '-- target 10000'
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, COSTS ON)
SELECT sum(discharges) FROM fact_ip WHERE avg_covered_charge >= :thr;

-- Restore default
ALTER TABLE fact_ip ALTER COLUMN avg_covered_charge SET STATISTICS -1;
ANALYZE fact_ip (avg_covered_charge);
\echo
\echo 'Done. Statistics target reset to default.'
