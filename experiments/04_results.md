# Experiment 4 - Join algorithms: 2023 vs 2024 payments per hospital and DRG

Script: `experiments/04_joins.sql`. Query: for every (hospital `ccn`, `drg_cd`) reported in both 2023 and 2024, compare Medicare payment: `fact_ip a JOIN fact_ip b ON a.ccn = b.ccn AND a.drg_cd = b.drg_cd WHERE a.report_year = 2023 AND b.report_year = 2024`.

Inputs: 146,427 rows (1,505 heap pages) for 2023 and 145,879 rows (1,484 pages) for 2024. **True join size: 117,812 matching pairs.** PostgreSQL 16 test machine, default settings, parallel workers off, warm cache. Timings are repeatable only to about +/-15% (the identical hash-join plan took 188 ms and 219 ms in two runs), so compare plans, buffer counts and cost figures, and quote your own Mac timings.

## Your Mac run (PostgreSQL 18) - use these numbers in the report

Same plans as the sandbox. Inputs: 1,501 and 1,481 heap pages; join size 117,812; planner estimate 63,774 (0.54x).

| Strategy | Pages touched (shared + temp) | Planner cost | Time |
|---|---:|---:|---:|
| Hash join (planner's choice, 2 batches) | 3,328 + 1,452 temp | 57,098 | 115 ms (113 ms forced) |
| Sort-merge, explicit sort | 3,329 + 2,194 temp | 84,367 | 412 ms |
| Sort-merge, primary-key order (no sort) | 6,078 | 89,164 | 108 ms |
| Nested loop with index | 557,102 | 184,924 | 410 ms |

hash join vs work_mem (Mac): 64 kB: 32 batches, 171 ms; 256 kB: 32 batches, 165 ms; 1 MB: 8 batches, 137 ms; 4 MB: 2 batches, 118 ms; 64 MB: 1 batch (no temp files), 97 ms. (My sandbox used 128 batches at 64 kB; PostgreSQL 18 evidently limits the batch count at tiny work_mem, so quote your own table.)

Two points differ from the sandbox text below:
- **On your Mac the sort-free merge join is a tie with the hash join (108 vs 113-115 ms), not clearly faster.** The honest statement is: with the inputs already in key order, merge join is as fast as hash join and needs no temp files, but the planner's cost for it (89,164) is 56% higher than the hash join's (57,098), so it never picks it.
- The nested loop here probed with the 2024 rows as the outer side (145,879 probes, 0.81 matching rows per probe), so the Memoize cache again had 0 hits.

## 1. Estimated vs actual join size (sandbox figures)

The planner estimated **60,910 rows against 117,812 actual (0.52x)**. The join condition has two columns (`ccn`, `drg_cd`); selectivities are combined as if the two columns were independent, but a hospital that reports a DRG in one year very likely reports it in the next. It is the same independence-assumption failure as Experiments 1 and 3, now in a join. It did not change the plan here (see 2).

## 2. The four strategies

| Strategy | Plan | Pages touched (shared + temp) | Planner cost | Time |
|---|---|---:|---:|---:|
| **Hash join** (planner's choice, 4 MB work_mem) | Bitmap scan both years, hash the 2023 side in **2 batches** (spills 363 pages to disk), probe with 2024 | 3,331 + 1,452 temp | 56,903 | ~190-220 ms |
| Sort-merge, explicit sort | Bitmap scan both years, two external sorts (4.4 MB each, to disk), merge | 3,331 + 2,194 temp | 83,846 | ~380 ms |
| Sort-merge, **no sort needed** | Index scans in primary-key order (`report_year, ccn, drg_cd`), merge directly | 6,195, no temp | 89,034 | ~100 ms |
| Nested loop with index | Scan one year, probe the primary key once per row (145,879 probes, Memoize cache gets 0 hits) | 557,104 | 183,754 | ~440 ms |

**Reading it.**
1. **Hash join wins in the planner's eyes**, and is a good choice: each input is read once (about 3,300 pages), a hash table is built on one side. Its only extra cost is the spill to disk (2 batches).
2. **Nested loop is the worst by a factor of ~170 in page accesses** (557,104 vs 3,331), even though every probe is an index lookup. With 146k outer rows, "cheap per probe" does not help. Memoize cannot help either because every (ccn, drg_cd) key is unique (0 hits, 145,879 misses).
3. **Sort-merge is only competitive if the sort is free.** With explicit sorts it was the slowest of the three set-based plans (the two sorts spill 4.4 MB each). But the table's primary key is (report_year, ccn, drg_cd), so the rows of one year are already stored in (ccn, drg_cd) order: a merge join directly over the index needs no sorting and was as fast as the hash join in the warm-cache run (about 100 ms, no temp files; fastest in my sandbox run, a tie on your Mac). **Caveat:** the planner estimated this plan as the most expensive after nested loop (89,034), because its cost model charges random page reads for the index scan; it is fast here only because the table was loaded in key order and sits in cache. That mismatch between estimated and actual cost is a useful point for the report, but do not claim merge join is generally better.
4. A lesson from the design: the physical order produced by the primary key makes a merge join between years cheap. This is an argument for keeping (report_year, ccn, drg_cd) as the key's column order.

## 3. Hash join vs work_mem

| work_mem | Batches | Hash table in memory | Temp pages written | Time |
|---|---:|---:|---:|---:|
| 64 kB | 128 | 72 kB | 1,527 | 245 ms |
| 256 kB | 32 | 298 kB | 1,432 | 237 ms |
| 1 MB | 8 | 1.2 MB | 1,274 | 198 ms |
| 4 MB (default) | 2 | 4.8 MB | 726 | 172 ms |
| 64 MB | 1 | 9.5 MB | 0 | 161 ms |

The hash table for the 2023 side needs about 9.5 MB. At the default 4 MB it does not fit, so PostgreSQL splits both inputs into 2 partitions (batches) by hash value and joins one at a time (the Grace/hybrid hash join of the textbook); each extra batch re-reads and re-writes the data that did not fit. Fewer batches means fewer temp pages and a faster join; the cost does not explode because each pass over the partitions is sequential I/O.

## 4. Textbook block-I/O formulas vs measurement

With B(2023) = 1,505 pages, B(2024) = 1,484 pages (measured) and an assumed M = 100 memory pages:

| Algorithm | Formula | Block I/Os | PostgreSQL measured (pages) |
|---|---|---:|---:|
| Block nested loop (no index) | B_R + ceil(B_R / (M-2)) x B_S | 25,249 | not used by PostgreSQL |
| Index nested loop (height 3) | B_R + n_R x 3 | 440,786 | 557,104 (index probes; includes heap fetch) |
| Grace hash join | 3 (B_R + B_S) | 8,967 | 3,331 read + 1,452 temp = 4,783 |
| Sort-merge (B < M^2) | 3 (B_R + B_S) | 8,967 | 3,331 read + 2,194 temp = 5,525 |

The ordering matches (nested loop with index >> block nested loop > hash = sort-merge): index nested loop is the worst here because the outer side has 146k rows. The formulas over-count the hash and sort-merge cases because they assume every page is written out and read back, whereas PostgreSQL reads each input once and spills only part of it (about 1,450 temp pages for the hash join, 2,200 for the sort-merge).

## Takeaways for the report
1. For a large equi-join between two big, unsorted inputs, hash join is the right choice; nested loop with an index loses by two orders of magnitude in page accesses at ~146k outer rows.
2. The join size estimate was 0.52x of the real size because of the independence assumption on the composite key; in this case it did not change the chosen plan.
3. Hash join performance depends on work_mem through the number of batches (spill); 4 MB gives 2 batches, 64 MB none.
4. Merge join is cheap when both inputs already arrive sorted; the planner's cost model overestimates the index-order scan here.
5. Plan costs and page counts are stable; milliseconds are not. Rerun on your Mac for the timings.
