# Experiment 3 — Stale optimizer statistics

Script: `experiments/03_stale_statistics.sql`. Runs entirely on TEMP copies (`fact_ip` and its real statistics are untouched; temp tables are never autovacuumed, so "stale" stays stale).

**Scenario.** Statistics were last gathered when only 2013–2016 was loaded (806,846 rows). Then 2017–2024 (1,324,286 more rows, 62% of the final 2,131,132) was bulk-loaded and `ANALYZE` was not run. The planner still believes the table holds 806,846 rows' worth of statistics and only 4 distinct `report_year` values (2013–2016). Data drifts as well: the share of rows with covered charge ≥ $100k rises from 10.4% (2013) to 28.5% (2024), the median from $32.9k to $61.6k.

## Estimated vs actual rows (estimate ÷ actual)

| Predicate on `fs` | Actual | Stale estimate | Fresh estimate | Error stale | Error fresh |
|---|---:|---:|---:|---:|---:|
| charge ≥ old p50 | 1,283,660 | 1,066,753 | 1,286,191 | 0.83 | 1.00 |
| charge ≥ old p75 | 718,160 | 532,697 | 727,627 | 0.74 | 1.01 |
| charge ≥ $100,000 | 377,225 | 253,552 | 376,899 | 0.67 | 1.00 |
| charge ≥ old p90 | 322,871 | 210,831 | 321,051 | 0.65 | 0.99 |
| report_year = 2013 | 207,896 | 543,748 | 206,578 | **2.62** | 0.99 |
| **report_year = 2024** | 145,879 | **1** | 148,327 | **≈ 0 (146,000× too low)** | 1.02 |
| 2024 AND charge ≥ $100,000 | 41,637 | **1** | 26,232 | ≈ 0 | 0.63 |

("old pNN" = percentile of the 2013–2016 data.)

**What the numbers say**
1. **Drifting values → moderate error.** The stale histogram describes cheaper hospital charges, so "charge ≥ x" is under-estimated by 17–35%. The row count itself is fine: PostgreSQL scales selectivities by the table's *current* physical size, so only the *shape* of the distribution is stale.
2. **New values → catastrophic error.** `report_year = 2024` is a value that never appeared when statistics were collected. It is not in the most-common-values list, so the planner estimates the minimum, **1 row, against 145,879 actual**. The same collapse hits any predicate combined with it (`AND charge ≥ $100k`: 1 vs 41,637).
3. **Old values are over-estimated.** `report_year = 2013` had a 25.7% share of the old data; that frequency is applied to the new, larger table (2.6× too many rows).
4. **Fresh statistics fix (1)–(3)**, to within 2%. The last row remains 0.63 even with fresh statistics: the year/charge combination breaks the planner's independence assumption (charges rise with year), the same effect as in Experiment 1.

## Plans: stale vs fresh

**Plan A — join of the 2024 rows to `provider_year`**

| | Stale | Fresh |
|---|---|---|
| Rows estimated for 2024 `fs` | 1 | 148,327 |
| Plan | **Nested Loop**: index scan on fs, then an index-only probe of `provider_year` for each of 145,879 rows | **Hash Join**: bitmap scan of fs, hash of the 2,906 provider-years |
| Probes into `provider_year` | 145,879 (291,740 buffer hits) | none (one 149 kB hash table) |
| Execution time | ~157 ms | ~29 ms |

The stale plan is the textbook failure: with an estimate of 1 row a nested loop looks cheapest (total cost 10.5), but it actually runs its inner side 145,879 times. A cost estimate of 10.5 against an actual workload of hundreds of thousands of page accesses is the clearest figure for the report. (The ~5× time gap is indicative only; temp tables go through a small private buffer cache.)

**Plan B — range scan `charge ≥ old p75`, summing discharges (actual 718,160 rows = 34%)**

| | Stale | Fresh |
|---|---|---|
| Estimate | 532,697 | 727,627 |
| Plan | Bitmap Index + Bitmap Heap Scan | Sequential Scan |
| Time | ~168 ms | ~373 ms |

The plan flipped to the seq scan once the estimate became accurate — which was *slower* in this run. This is not a case where stale statistics hurt; it shows that the bitmap/seq crossover (about one-third of the table) is close to a tie and that the cost model can pick the slower side near it. Temp tables are read through local buffers, so don't compare these milliseconds with Experiment 1. Use Plan A as the harmful example and Plan B as the "estimates change the plan" example.

## Takeaways for the report
1. Statistics are a snapshot. A bulk load changes the data but not `pg_statistic` until `ANALYZE` (or autovacuum's analyze, which needs ~10% + 50 rows changed per table by default — met immediately by a bulk load, but only after the next autovacuum cycle).
2. Drift in value distribution causes modest error; *new values outside the histogram / MCV list* cause a collapse to a 1-row estimate and the wrong join method.
3. Practical rule for this project: run `ANALYZE` after every yearly load (`03_load.sql` already does) — and especially before comparing plans.
4. Fresh statistics cannot repair correlated predicates (year vs charge, 0.63 here).
