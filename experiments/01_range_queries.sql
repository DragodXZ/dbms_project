-- 01_range_queries.sql : range queries on covered charges vs Medicare payments
-- Run from the project root:  psql -d cms_inpatient -f experiments/01_range_queries.sql
-- Look at three things in each plan: the scan type, estimated rows vs actual rows, and the buffers read.
-- Parallel workers are switched off so the plans are easy to read.

\pset pager off
SET max_parallel_workers_per_gather = 0;
VACUUM (ANALYZE) fact_ip;          -- sets the visibility map (needed for index-only scans) and refreshes statistics

-- Thresholds for the TOP 0.1% / 1% / 10% / 50% / 90% of rows by covered charge and by Medicare payment
SELECT percentile_disc(0.999) WITHIN GROUP (ORDER BY avg_covered_charge) AS c_001,
       percentile_disc(0.99)  WITHIN GROUP (ORDER BY avg_covered_charge) AS c_01,
       percentile_disc(0.90)  WITHIN GROUP (ORDER BY avg_covered_charge) AS c_10,
       percentile_disc(0.50)  WITHIN GROUP (ORDER BY avg_covered_charge) AS c_50,
       percentile_disc(0.10)  WITHIN GROUP (ORDER BY avg_covered_charge) AS c_90,
       percentile_disc(0.90)  WITHIN GROUP (ORDER BY avg_medicare_payment) AS m_p90,
       percentile_disc(0.10)  WITHIN GROUP (ORDER BY avg_medicare_payment) AS m_p10
FROM fact_ip \gset

-- ---------------------------------------------------------------- 1. single-column range, three scan strategies
-- Query A needs only the indexed column (index-only scan is possible); query B also reads discharges (heap access needed).
\echo === 1. Range on covered charge: the planner choice, then forced alternatives

\echo --- top 0.1% (about 2,100 rows)
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*)         FROM fact_ip WHERE avg_covered_charge >= :c_001;
EXPLAIN (ANALYZE, BUFFERS) SELECT sum(discharges)  FROM fact_ip WHERE avg_covered_charge >= :c_001;

\echo --- top 10% (about 213,000 rows)
EXPLAIN (ANALYZE, BUFFERS) SELECT sum(discharges)  FROM fact_ip WHERE avg_covered_charge >= :c_10;

\echo --- top 50% (about 1,066,000 rows): the crossover region
EXPLAIN (ANALYZE, BUFFERS) SELECT sum(discharges)  FROM fact_ip WHERE avg_covered_charge >= :c_50;

\echo --- top 90% (about 1,918,000 rows)
EXPLAIN (ANALYZE, BUFFERS) SELECT sum(discharges)  FROM fact_ip WHERE avg_covered_charge >= :c_90;

\echo === Same 10% query with the sequential scan forced
SET enable_indexscan = off; SET enable_bitmapscan = off; SET enable_indexonlyscan = off;
EXPLAIN (ANALYZE, BUFFERS) SELECT sum(discharges)  FROM fact_ip WHERE avg_covered_charge >= :c_10;
RESET enable_indexscan; RESET enable_bitmapscan; RESET enable_indexonlyscan;

\echo === Same 50% query with the index forced
SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS) SELECT sum(discharges)  FROM fact_ip WHERE avg_covered_charge >= :c_50;
RESET enable_seqscan;

-- ---------------------------------------------------------------- 2. histogram resolution at the tail
-- avg_covered_charge is stored as an equi-depth histogram: 100 buckets with about 21,000 rows each.
-- Inside the last bucket the planner assumes values are spread evenly, so it cannot see below ~1% of rows.
\echo === 2. The histogram behind the estimates
SELECT n_distinct, array_length(histogram_bounds::text::numeric[], 1) AS bounds
FROM pg_stats WHERE tablename = 'fact_ip' AND attname = 'avg_covered_charge';
-- first and last bucket edges: note how wide the last bucket is
SELECT (histogram_bounds::text::numeric[])[1]   AS lowest_bound,
       (histogram_bounds::text::numeric[])[100] AS second_last_bound,
       (histogram_bounds::text::numeric[])[101] AS highest_bound
FROM pg_stats WHERE tablename = 'fact_ip' AND attname = 'avg_covered_charge';

-- ---------------------------------------------------------------- 3. two ranges on correlated columns
-- Charges and Medicare payments move together (correlation about 0.81), but the planner multiplies selectivities.
\echo === 3. Charge AND Medicare payment ranges
\echo --- A: both in the top 10% (really common)
EXPLAIN (ANALYZE) SELECT count(*) FROM fact_ip WHERE avg_covered_charge >= :c_10 AND avg_medicare_payment >= :m_p90;
\echo --- B: high charge but low Medicare payment (really rare)
EXPLAIN (ANALYZE) SELECT count(*) FROM fact_ip WHERE avg_covered_charge >= :c_10 AND avg_medicare_payment <= :m_p10;

-- ---------------------------------------------------------------- 4. can extended statistics fix it?
\echo === 4. After CREATE STATISTICS (mcv)
CREATE STATISTICS fact_ip_charge_medicare (mcv) ON avg_covered_charge, avg_medicare_payment FROM fact_ip;
ANALYZE fact_ip;
EXPLAIN (ANALYZE) SELECT count(*) FROM fact_ip WHERE avg_covered_charge >= :c_10 AND avg_medicare_payment >= :m_p90;
EXPLAIN (ANALYZE) SELECT count(*) FROM fact_ip WHERE avg_covered_charge >= :c_10 AND avg_medicare_payment <= :m_p10;
DROP STATISTICS fact_ip_charge_medicare;
ANALYZE fact_ip;
