# External Assessment Integration

Compare the independent first assessments after each is complete. Check each material finding against the original evidence. Mark verified findings `CONFIRMED`, unresolved findings `PLAUSIBLE`, and contradicted or unsupported findings `REJECTED`. Keep supported findings regardless of reviewer agreement and merge duplicates.

Preserve the finding triage from the evaluation guide when deciding what to change:
- **Confirmed blockers** (material regressions or unmet explicit requirements, including proposal defects) must be resolved before approval. Classify by the behavior change, not the location of the defect.
- **Upstream / original design trade-offs (`trade-off`)** and **pre-existing / cross-module issues (`pre-existing` / `cross-module`)** are recorded as non-blocking notes or surfaced to the user for a decision. Do not expand scope into unrelated modules or rewrite upstream trade-offs merely to force unanimous `PASS`.
- Split independent topics only. Review related changes together with full context, regardless of diff size.

Disclose failed or incomplete reviews and exclude partial output from first-round conclusions. Apply the [evaluation guide](change-evaluation.md) to the verified findings, not the vote count. A confirmed blocker takes precedence; otherwise a missing required review or a decision-critical `PLAUSIBLE` finding means `INCONCLUSIVE`. Report the verdict, blockers, non-blocking notes, and remaining validation. For material disagreements, show each side's evidence and what would resolve it.

If a follow-up needs the host's or another reviewer's judgment as input, label it as a follow-up and preserve the independent assessments.
