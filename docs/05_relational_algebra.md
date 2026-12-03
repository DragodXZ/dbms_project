# Relational algebra for the analytical queries (`sql/05_queries.sql`)

**Relations (short names):** F = FACT_IP(report_year, ccn, drg_cd, discharges, avg_covered_charge, avg_total_payment, avg_medicare_payment); D = DRG_YEAR(report_year, drg_cd, drg_desc); P = PROVIDER_YEAR(report_year, ccn, provider_name, ..., zip5); ZY = ZIP_YEAR(report_year, zip5, ruca_code); Z = ZIP(zip5, state_abbr); R = RUCA(ruca_code, ruca_desc).

**Notation:** σ selection, π projection, ⨝ join (θ-join with the condition as subscript), ⟕ left outer join, ρ rename, − difference, ÷ division, γ grouping/aggregation (`γ grouping-attributes ; aggregates`), τ sorting. Top-k (`LIMIT`) and window functions are SQL extensions beyond classical algebra; where used they are written with the extended operator ω (window) and expressed with self-joins in the note beneath.

Views used: Y = vw_yearly_utilization, H = vw_hospital_summary, A = vw_payment_anomalies, B = vw_payment_benchmark (definitions in `sql/04_views.sql`).

---

**Q1. Top 10 DRGs by discharges, 2024**

τ_{discharges ↓} ( γ_{drg_cd, drg_desc ; SUM(discharges) → discharges} ( σ_{report_year = 2024} ( F ⨝_{F.report_year = D.report_year ∧ F.drg_cd = D.drg_cd} D ) ) ), first 10 tuples.

Optimised form (selection pushed below the join): F₂₀₂₄ = σ_{report_year=2024}(F); D₂₀₂₄ = σ_{report_year=2024}(D); then join and group. Result: DRG 871 first with 577,119 discharges.

**Q2. States by weighted Medicare payment (≥ 20 hospitals), 2024**

T = σ_{report_year=2024}(F) ⨝_{F.report_year=P.report_year ∧ F.ccn=P.ccn} P ⨝_{P.zip5=Z.zip5} Z
G = γ_{state_abbr ; COUNT(DISTINCT ccn) → hospitals, SUM(discharges) → d, SUM(discharges·avg_medicare_payment) → w} (T)
Answer = π_{state_abbr, hospitals, d, w/d} ( σ_{hospitals ≥ 20} (G) ), sorted by w/d descending.

(`HAVING` is a selection applied after the grouping.)

**Q3. Hospital-years by rural-urban class, 2024**

π_{ruca_desc, count} ( γ_{ruca_desc ; COUNT(*) → count} ( σ_{report_year=2024}(P) ⨝_{P.report_year=ZY.report_year ∧ P.zip5=ZY.zip5} ZY ⟕_{ZY.ruca_code=R.ruca_code} R ) )

The outer join keeps hospitals whose ZIP has no RUCA code (NULL ruca_code); an inner join would silently drop them.

**Q4. Year-over-year growth**

Y(report_year, d) = γ_{report_year ; SUM(discharges) → d}(F). The window function `lag` is the self-join on the previous year:
π_{Y.report_year, Y.d, Y'.d, 100·(Y.d − Y'.d)/Y'.d} ( Y ⟕_{Y.report_year = Y'.report_year + 1} ρ_{Y'}(Y) )

**Q5. Top 3 hospitals per state (RANK), 2024**

H₂₀₂₄ = σ_{report_year=2024}(H). RANK = 1 + number of hospitals in the same state with strictly more discharges:
ω_{rank = 1 + |{ h' ∈ H₂₀₂₄ : h'.state = h.state ∧ h'.discharges > h.discharges }|}(H₂₀₂₄)
Answer = π ( σ_{rank ≤ 3 ∧ state ∈ S5}(…) ) where S5 = the five states with the largest total discharges = first 5 of τ_{d ↓}(γ_{state ; SUM(discharges) → d}(H₂₀₂₄)).

**Q6. Hospitals that reported in every year (division)**

π_{ccn, report_year}(P) ÷ π_{report_year}(D), then count the result with γ_{; COUNT(*)}.
Result: 2,730 hospitals reported in all 12 years.

**Q7. Hospitals in 2023 but not in 2024 (difference)**

π_{ccn}(σ_{report_year=2023}(P)) − π_{ccn}(σ_{report_year=2024}(P)). Result: 75 hospitals.

**Q8. Medicare payment change 2023→2024 for DRG 871 (self-join)**

A = ρ_A( σ_{report_year=2023 ∧ drg_cd='871' ∧ discharges ≥ 50}(F) )
B = ρ_B( σ_{report_year=2024 ∧ discharges ≥ 50}(F) )
Answer = π_{ccn, provider_name, A.discharges, B.discharges, A.avg_medicare_payment, B.avg_medicare_payment, 100·(B.pay − A.pay)/A.pay} ( A ⨝_{A.ccn=B.ccn ∧ A.drg_cd=B.drg_cd} B ⨝_{B.ccn=P.ccn ∧ P.report_year=2024} P ), top 10 by change.

The three selections are pushed below the joins, so the self-join works on 2,240 rows (A) and 21,797 rows (B) instead of about 146,000 rows per year.

**Q9. Extreme high-payment anomalies, 2024**

E = σ_{avg_medicare_payment > 0 ∧ discharges ≥ 20}(F)
B = σ_{peers ≥ 20 ∧ sd > 0} ( γ_{report_year, drg_cd ; COUNT(*) → peers, AVG(ln p) → μ, STDDEV(ln p) → sd, EXP(AVG(ln p)) → benchmark} (E) )
A = π_{…, z = (ln p − μ)/sd, deviation = 100·(p − benchmark)/benchmark} ( E ⨝_{report_year, drg_cd} B )
Answer = σ_{report_year=2024 ∧ z ≥ 3}(A), sorted by z descending, first 10. (View `vw_payment_benchmark` is B, `vw_payment_anomalies` is A.)

**Q10. Range query on charges and payments, 2024**

γ_{; COUNT(*), SUM(discharges)} ( σ_{report_year=2024 ∧ avg_covered_charge ≥ 500000 ∧ avg_medicare_payment ≤ 20000}(F) )

This is the query shape studied in Experiments 1–2 (two correlated range conditions). Result: 14 observations, 315 discharges.

**Q11. Hospitals above the national weighted Medicare payment, 2024**

c = π_{wtd_avg_medicare_payment}(σ_{report_year=2024}(Y));  answer = γ_{; COUNT(*)} ( σ_{report_year=2024 ∧ wtd_avg_medicare_payment > c}(H) ).
Result: 708 of 2,906 hospitals. (c is a one-tuple relation, used as a scalar.)

**Q12. Running total and 3-year moving average**

Cumulative: γ_{Y₁.report_year ; SUM(Y₂.d) → cum} ( ρ_{Y₁}(Y) ⨝_{Y₂.report_year ≤ Y₁.report_year} ρ_{Y₂}(Y) ).
Moving average: replace the join condition by Y₁.report_year − 2 ≤ Y₂.report_year ≤ Y₁.report_year and use AVG.

**Q13. Five largest DRGs by year (pivot)**

γ_{report_year ; SUM(discharges · [drg_cd='871']) → drg_871, …, SUM(discharges · [drg_cd='872']) → drg_872}(F), where [·] is 1 if the condition holds and 0 otherwise (generalised projection before the grouping). Equivalent form: five selections σ_{drg_cd=c}(F), each grouped by year, joined on report_year.

**Q14. ZIP-years with no RUCA code**

γ_{report_year ; COUNT(*)} ( σ_{ruca_code IS NULL}(ZY) ). Result: 13 ZIP-years in total (7 of the 12 years).

---

## Optimisation example (heuristic rules) - for the report

Q8 as written in SQL joins whole years of F first. A naive plan: π(σ(A × B × P)) with all selections on top. Rules applied: (1) split the conjunctive selection; (2) push each selection to the relation it mentions (σ_{report_year=2023 ∧ drg_cd='871' ∧ discharges≥50} onto A, σ_{report_year=2024 ∧ discharges≥50} onto B); (3) replace the Cartesian products with joins using the equality conditions; (4) push projections so only ccn, discharges and avg_medicare_payment travel up. The cost-based optimiser then chooses the join algorithm; Experiment 4 measures hash, merge and nested-loop joins for the unfiltered version of this join.
