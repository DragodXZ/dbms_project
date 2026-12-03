# Experiment 1: range queries on covered charges and Medicare payments

Script: `experiments/01_range_queries.sql` (reproduces sections 1-4). Table: `fact_ip`, 2,131,132 rows, 21,458 pages (168 MB). Indexes: B-tree on `avg_covered_charge` (81 MB) and on `avg_medicare_payment`.

**How these numbers were produced:** PostgreSQL 16 on a Linux test machine, default settings (shared_buffers 128 MB, work_mem 4 MB, random_page_cost 4, default_statistics_target 100), parallel workers off, table fully cached in memory, `VACUUM (ANALYZE)` run first. Each query was run twice and the second run kept. **Repeat runs differ by up to about 40%, so compare plans and buffer counts, not single timings.** Rerun the script on your own machine for the numbers you put in the report; the plans and estimate errors should look the same, the milliseconds will not.

## Your Mac run (PostgreSQL 18, second run of the script) - use these timings in the report

Plans and estimates match the sandbox run above; timings differ because of the machine and cache state.

| Query (SUM(discharges) unless noted) | Planner's plan | Time | Forced alternative | Time |
|---|---|---:|---|---:|
| top 0.1%, COUNT(*) | Index Only Scan (14 buffers) | 0.28 ms | - | - |
| top 0.1% | Bitmap Heap Scan | 2.0 ms | - | - |
| top 10% | Bitmap Heap Scan | 55.8 ms | Seq Scan | 168.8 ms |
| top 50% | Seq Scan | 208.9 ms | Bitmap Heap Scan | 189.1 ms |
| top 90% | Seq Scan | 251.1 ms | - | - |

- **Cold vs warm cache.** The first run of the script on the Mac had the top-10% bitmap scan at 224 ms (slower than the forced seq scan at 172 ms); the second run gave 55.8 ms vs 168.8 ms. The first run most likely hit a cold OS cache. Quote the second run and say so.
- **Planner is slightly conservative on this machine.** At 50% the planner chose a seq scan (209 ms) while the forced bitmap scan was a little faster (189 ms): a near-tie in which the cost model (random_page_cost = 4, tuned for spinning disks) favours the sequential side. This is a good motivation for the `random_page_cost = 1.1` experiment below.
- **Extended statistics again no help:** after `CREATE STATISTICS ... (mcv)` condition A was estimated at 22,127 (actual 138,465) and B at 21,514 (actual 10). Before: 21,590 and 21,253.
- **Histogram:** 101 bounds = 100 buckets, lowest 4,588, second-last 393,858, highest 2,900,384. The highest bound comes from the 30,000-row ANALYZE sample, so it is not the true maximum (about 3.7M) and changes from run to run.

## Findings (sandbox run)

1. **The index wins for selective ranges and loses for wide ones.** For the top 0.01% of charges an index-only scan touched 5 pages instead of 21,458 (0.08 ms vs 323 ms). For `SUM(discharges)`, which needs the table rows, the bitmap scan beat the sequential scan up to the top 25% (229 ms vs 326 ms). At about 50% the two cost the same, and the planner switched to a sequential scan. At 90% the sequential scan was clearly better.
2. **Index-only scans push the crossover higher.** `COUNT(*)` can be answered from the index alone, so the planner kept using it up to 50% of rows (242 ms vs 372 ms). This only works after `VACUUM`, which sets the visibility map.
3. **Estimates are accurate down to about 1% of rows and poor below that.** With 100 histogram buckets, each bucket holds about 21,000 rows, and the last bucket (charges from 402,023 up to 3,718,436) is very wide, so the planner assumes values are spread evenly inside it. Estimated vs actual rows: top 1% 21,309 vs 21,312 (exact); top 0.1% 20,090 vs 2,132 (9.4x too high); top 0.01% 17,617 vs 214 (82x too high). These errors did not change the plan here, but they would matter for joins built on top of such a range.
4. **Two ranges on correlated columns break the independence assumption.** Charges and Medicare payments have correlation 0.81. The planner multiplies the two selectivities, so it is far off in both directions (table below).
5. **Extended statistics did not help.** `CREATE STATISTICS ... (mcv)` on the two columns changed the estimates by only a few percent for range conditions (negative result, worth reporting).

## 1. Single-column range on covered charge (top x% of rows)

| Top x% | Actual rows | Est. rows (histogram) | Est. / actual | Plan chosen: COUNT(*) | Plan chosen: SUM(discharges) | SUM, planner choice (ms) | SUM, forced seq scan (ms) | SUM, forced index (ms) | Pages read: seq / index-only |
|---|---|---|---|---|---|---|---|---|---|
| 0.01% | 214 | 17,617 | 82.32x | Index Only Scan | Bitmap Heap Scan | 0.2 | 465.8 | 0.3 | 21,458 / 5 |
| 0.1% | 2,132 | 20,090 | 9.42x | Index Only Scan | Bitmap Heap Scan | 2.0 | 279.5 | 2.0 | 21,458 / 14 |
| 1% | 21,312 | 21,309 | 1.00x | Index Only Scan | Bitmap Heap Scan | 14.4 | 252.5 | 13.7 | 21,458 / 110 |
| 5% | 106,557 | 105,381 | 0.99x | Index Only Scan | Bitmap Heap Scan | 53.4 | 294.6 | 64.2 | 21,458 / 550 |
| 10% | 213,114 | 216,715 | 1.02x | Index Only Scan | Bitmap Heap Scan | 103.2 | 282.2 | 151.9 | 21,458 / 1,051 |
| 25% | 532,784 | 535,344 | 1.00x | Index Only Scan | Bitmap Heap Scan | 228.6 | 326.1 | 208.3 | 21,458 / 2,550 |
| 50% | 1,065,567 | 1,070,666 | 1.00x | Index Only Scan | Seq Scan | 493.1 | 350.9 | 358.7 | 21,458 / 5,200 |
| 90% | 1,918,019 | 1,917,441 | 1.00x | Seq Scan | Seq Scan | 570.8 | 443.4 | 591.4 | 21,458 / 9,340 |

(The same pattern holds for `avg_medicare_payment`: at the top 0.01% the planner chose an index-only scan for COUNT(*) and a bitmap scan for SUM; at 50% it kept the index for COUNT(*) and went sequential for SUM; at 90% both sequential. Estimated vs actual rows were 16,787 vs 214 at 0.01%, 19,591 vs 2,132 at 0.1%, and 21,309 vs 21,312 at 1%.)

## 3. Two ranges at once: charge and Medicare payment (independence assumption)

| Condition | Actual rows | Estimated | Off by | Estimated after extended (mcv) statistics |
|---|---|---|---|---|
| A: charge >= P90 AND medicare >= P90 | 138,465 | 21,700 | 6.4x too low | 20,954 |
| B: charge >= P90 AND medicare <= P10 | 10 | 21,302 | 2,130x too high | 20,985 |
| C: charge P40-P60 AND medicare P40-P60 | 136,013 | 86,055 | 1.6x too low | 85,041 |

Thresholds: charge P90 = 140,646.00; Medicare P90 = 26,259.23; Medicare P10 = 4,164.38; P40-P60 charge 35,859.38 to 54,386.53; P40-P60 Medicare 7,322.19 to 10,507.00.

## Ideas for the next run

- Lower `random_page_cost` to 1.1 (typical for SSDs) and see whether the planner now chooses the bitmap scan at 50%. (Not tested yet.)
- Done in Experiment 2: raising `default_statistics_target` and comparing equi-width vs equi-depth histograms.
