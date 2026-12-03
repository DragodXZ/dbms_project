-- =====================================================================
-- Experiment 4: join algorithms - 2023 vs 2024 (same hospital + same DRG)
--   For every (ccn, drg_cd) reported in both years, how did Medicare payment change?
--   fact_ip(2023) JOIN fact_ip(2024) ON ccn, drg_cd
-- Compares: hash join, sort-merge join (explicit sort), sort-merge join (pre-sorted by the
-- primary-key index), nested loop with index, hash join under different work_mem,
-- and the textbook block-I/O formulas against what PostgreSQL really did.
--
-- Run:  psql -d cms_inpatient -f experiments/04_joins.sql
-- Only session settings are changed; nothing is written to your tables.
-- =====================================================================
\pset pager off
SET max_parallel_workers_per_gather = 0;
VACUUM (ANALYZE) fact_ip;

\echo
\echo '== 0. Inputs: rows and heap pages of each year =='
SELECT report_year, count(*) AS row_count,
       count(DISTINCT (ctid::text::point)[0]) AS heap_pages
FROM fact_ip WHERE report_year IN (2023, 2024) GROUP BY report_year ORDER BY report_year;

\echo
\echo '== 0b. True join size (pairs present in both years) =='
SELECT count(*) AS matching_pairs
FROM fact_ip a JOIN fact_ip b USING (ccn, drg_cd)
WHERE a.report_year = 2023 AND b.report_year = 2024;

\echo
\echo '== 1. Planner default =='
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), avg(b.avg_medicare_payment / nullif(a.avg_medicare_payment, 0))
FROM fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd
WHERE a.report_year = 2023 AND b.report_year = 2024;

\echo
\echo '== 2. Hash join forced =='
SET enable_mergejoin = off; SET enable_nestloop = off;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), avg(b.avg_medicare_payment / nullif(a.avg_medicare_payment, 0))
FROM fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd
WHERE a.report_year = 2023 AND b.report_year = 2024;
RESET enable_mergejoin; RESET enable_nestloop;

\echo
\echo '== 3. Sort-merge join forced (inputs are sorted first) =='
SET enable_hashjoin = off; SET enable_nestloop = off;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), avg(b.avg_medicare_payment / nullif(a.avg_medicare_payment, 0))
FROM fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd
WHERE a.report_year = 2023 AND b.report_year = 2024;

\echo
\echo '== 4. Sort-merge join, no sort step: read both years in primary-key order (report_year, ccn, drg_cd) =='
SET enable_bitmapscan = off; SET enable_seqscan = off; SET enable_sort = off;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), avg(b.avg_medicare_payment / nullif(a.avg_medicare_payment, 0))
FROM fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd
WHERE a.report_year = 2023 AND b.report_year = 2024;
RESET enable_bitmapscan; RESET enable_seqscan; RESET enable_sort;
RESET enable_hashjoin; RESET enable_nestloop;

\echo
\echo '== 5. Nested loop forced (index probe on the primary key for each 2023 row) =='
SET enable_hashjoin = off; SET enable_mergejoin = off;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*), avg(b.avg_medicare_payment / nullif(a.avg_medicare_payment, 0))
FROM fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd
WHERE a.report_year = 2023 AND b.report_year = 2024;
RESET enable_hashjoin; RESET enable_mergejoin;

-- 6. Hash join under different work_mem: how many batches (partitions spilled to disk)?
\echo
\echo '== 6. Hash join vs work_mem =='
CREATE TEMP TABLE wm (work_mem text, batches int, hash_mem_kb bigint, temp_blocks_written bigint, exec_ms numeric);
SET enable_mergejoin = off; SET enable_nestloop = off;
DO $$
DECLARE w text; j jsonb;
BEGIN
  FOREACH w IN ARRAY ARRAY['64kB','256kB','1MB','4MB','64MB'] LOOP
    EXECUTE format('SET work_mem = %L', w);
    EXECUTE $q$EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
      SELECT count(*), avg(b.avg_medicare_payment / nullif(a.avg_medicare_payment, 0))
      FROM fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd
      WHERE a.report_year = 2023 AND b.report_year = 2024$q$ INTO j;
    INSERT INTO wm VALUES (w,
      (jsonb_path_query_first(j, 'strict $.** ? (exists(@."Hash Batches")) ."Hash Batches"'))::text::int,
      (jsonb_path_query_first(j, 'strict $.** ? (exists(@."Peak Memory Usage")) ."Peak Memory Usage"'))::text::bigint,
      (j->0->'Plan'->>'Temp Written Blocks')::bigint,
      (j->0->>'Execution Time')::numeric);
  END LOOP;
END $$;
RESET work_mem; RESET enable_mergejoin; RESET enable_nestloop;
SELECT work_mem, batches, hash_mem_kb AS hash_table_kb, temp_blocks_written, round(exec_ms) AS exec_ms FROM wm;

-- 7. Textbook block-I/O cost (8 kB blocks) from the measured page counts
\echo
\echo '== 7. Textbook block-I/O formulas (M = 100 memory pages assumed) =='
WITH p AS (
  SELECT (SELECT count(DISTINCT (ctid::text::point)[0]) FROM fact_ip WHERE report_year = 2023) AS br,
         (SELECT count(DISTINCT (ctid::text::point)[0]) FROM fact_ip WHERE report_year = 2024) AS bs,
         (SELECT count(*) FROM fact_ip WHERE report_year = 2023) AS nr,
         100 AS m
)
SELECT br AS pages_2023, bs AS pages_2024, m AS memory_pages,
       br + ceil(br::numeric / (m - 2)) * bs               AS block_nested_loop,
       br + nr * 3                                         AS index_nested_loop_height3,
       3 * (br + bs)                                       AS grace_hash,
       3 * (br + bs)                                       AS sort_merge_if_B_lt_M2
FROM p;

\echo
\echo 'Done.'
