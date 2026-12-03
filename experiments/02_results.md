# Experiment 2 — Histogram resolution and type (equi-depth vs equi-width)

Column: `fact_ip.avg_covered_charge` (2,131,132 rows; median ≈ $44k, p99 ≈ $401k, max ≈ $3.7M — heavily right-skewed).
Script: `experiments/02_histograms.sql`. PostgreSQL 16 test cluster. Estimates come from `EXPLAIN` (no execution); actuals from `count(*)`.

PostgreSQL's histogram is **equi-depth**: each bucket holds about the same number of rows. The number of buckets equals `default_statistics_target` (per column: `ALTER TABLE … SET STATISTICS n`). ANALYZE samples 300 × target rows, so target 10000 reads the whole table (2.1M rows < 3M).

## A. Equi-depth, varying the number of buckets

Estimated rows (your Mac, PostgreSQL 18; actual in second column):

| Predicate | Actual | 10 buckets | 100 (default) | 1000 | 10000 |
|---|---:|---:|---:|---:|---:|
| charge >= p50 (top 50%) | 1,065,567 | 1,042,766 | 1,063,877 | 1,068,940 | 1,065,565 |
| >= p90 (top 10%) | 213,114 | 213,094 | 214,867 | 213,567 | 213,123 |
| >= p99 (top 1%) | 21,312 | 207,688 | 23,091 | 21,866 | 21,324 |
| >= p99.9 (top 0.1%) | 2,132 | 195,813 | 20,112 | 2,134 | 2,132 |
| >= p99.99 (top 0.01%) | 214 | 171,708 | 17,637 | 1,870 | 213 |
| band p40-p41 | 21,312 | 18,933 | 20,349 | 21,122 | 21,298 |
| band p99.0-p99.1 | 2,131 | 352 | 1,795 | 2,069 | 2,146 |

Error factor (estimate / actual):

| Predicate | 10 | 100 | 1000 | 10000 |
|---|---:|---:|---:|---:|
| top 50% | 0.98 | 1.00 | 1.00 | 1.00 |
| top 10% | 1.00 | 1.01 | 1.00 | 1.00 |
| top 1% | 9.75 | 1.08 | 1.03 | 1.00 |
| top 0.1% | 91.84 | 9.43 | 1.00 | 1.00 |
| top 0.01% | 802.37 | 82.42 | 8.74 | 1.00 |
| band p99.0-p99.1 | 0.17 | 0.84 | 0.97 | 1.01 |

**Reading it.**
- Where the data is dense (the body of the distribution) 10 buckets are already enough: errors stay within about 10%.
- Error appears when the predicate's selectivity is smaller than one bucket (1/target of the table). With 100 buckets a bucket is about 1% of rows, so the top 0.1% and 0.01% are over-estimated 9.4x and 82x. These two figures were identical in the sandbox run and on the Mac, so they are reproducible. 1000 buckets fix the 0.1% tail (1.00x), 10000 buckets give essentially exact estimates for everything, including the 0.01% tail.
- **Sampling noise matters at low targets.** ANALYZE samples 300 x target rows, so for target 100 the bucket boundaries move between runs. The narrow band p99.0-p99.1 was estimated at 151 rows (0.07x) in my sandbox run and 1,795 rows (0.84x) in yours, so do not report a fixed error for it at the default target. At 10 buckets it was 352 rows (0.17x) in both runs.
- Rule of thumb from the data: the estimate is reliable down to a selectivity of about 1/target.

### Cost of the finer histograms (Mac)

| Target | Buckets stored | ANALYZE time (this column) | pg_stats row size |
|---:|---:|---:|---:|
| 10 | 10 | 12 ms | ~0.4 KB |
| 100 | 100 | 64 ms | ~1.8 KB |
| 1000 | 1,000 | 316 ms | ~7 KB |
| 10000 | 10,000 | 1,331 ms | ~100 KB |

(The pg_stats row size is `pg_column_size` of the stats row, an approximation.) Higher targets cost more ANALYZE time and more planning-time work for every query that reads the histogram. The extra cost is small here; on a column nobody range-filters in the tail it is wasted. Per-column targets (only on `avg_covered_charge` / `avg_medicare_payment`) are the sensible compromise.

## B. Hand-built equi-width histogram (100 buckets from min to max)

The 100 equal-width buckets are badly unbalanced: **bucket 1 holds 1,784,098 rows (83.7%)**, and only 48 of the 100 buckets contain any rows at all.

| Predicate | Actual | Equi-width (100) | Equi-depth (100) | err equi-width | err equi-depth |
|---|---:|---:|---:|---:|---:|
| top 50% | 1,065,567 | 1,399,604 | 1,063,877 | 1.31 | 1.00 |
| top 10% | 213,114 | 262,790 | 214,867 | 1.23 | 1.01 |
| band p40-p41 | 21,312 | 12,613 | 20,349 | 0.59 | 0.95 |
| top 1% | 21,312 | 22,358 | 23,091 | 1.05 | 1.08 |
| top 0.1% | 2,132 | 2,156 | 20,112 | 1.01 | 9.43 |
| band p99.0-p99.1 | 2,131 | 3,158 | 1,795 | 1.48 | 0.84 |
| top 0.01% | 214 | 214 | 17,637 | 1.00 | 82.42 |

Equi-width is the mirror image of equi-depth: it is wrong in the dense body (one bucket holds 84% of rows and interpolation inside it is crude — 31% error on "top 50%", 41% under-estimate on a 1% band) and accurate in the sparse tail, where its narrow buckets happen to be nearly empty. Equi-depth spends its buckets where the rows are, which is why it is the better general-purpose choice for skewed data like charges; its weakness is only the last, very wide, bucket(s). Note the equi-width histogram here is hand-computed in SQL — PostgreSQL does not offer it.

## C. Did the better estimate change the plan?

Not in these queries. For `SELECT sum(discharges) … WHERE avg_covered_charge ≥ p99.9` the plan is a Bitmap Index Scan + Bitmap Heap Scan at target 10 *and* target 10000; only the cost estimate changed (29,745 → 6,345) and the row estimate (195,816 → 2,132). The same holds for a join on top-1% rows: Nested Loop with a Memoize on the primary-key index both times (estimate 207,989 → 21,324 rows). The execution-time differences in the raw output come from cold vs warm cache (`read=1261` vs `hit=1334` buffers), not from the plan — do not cite them as a speed-up. A bad estimate matters when it pushes the planner across a crossover (index vs seq scan, nested loop vs hash join); in this dataset the index/bitmap choice is robust for these thresholds, so the main consequence is wrong *costs and row counts*, which would feed into larger plans (join order, memory for hash/sort nodes).

## Takeaways for the report
1. Equi-depth histograms: accuracy is limited by selectivity < 1/(number of buckets); raising the target to 1000 fixes the 0.1% tail, 10000 fixes the 0.01% tail.
2. At low targets the bucket boundaries depend on the random ANALYZE sample, so narrow-band estimates in the tail vary from run to run (0.07x in one run, 0.84x in another at the default).
3. Equi-width buckets are poor for this skewed column (84% of rows in one bucket) except in the tail.
4. Better estimates changed costs and cardinalities but not the chosen plan for these queries.
5. Timings were taken on a Linux test machine; rerun on your Mac before quoting milliseconds. Row estimates at target 10000 (full-table sample) matched my sandbox almost exactly; at lower targets ANALYZE samples randomly and values differ slightly between runs.
