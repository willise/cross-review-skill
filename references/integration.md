# External Assessment Integration

Compare the independent first assessments after each is complete. Check each material finding against the original evidence. Mark verified findings `CONFIRMED`, unresolved findings `PLAUSIBLE`, and contradicted or unsupported findings `REJECTED`. Keep supported findings regardless of reviewer agreement and merge duplicates.

Preserve the finding triage from the evaluation guide when deciding what to change:
- **Blocking regressions (`regression`)** introduced by this change must be fixed or clearly resolved before shipping.
- **Upstream / original design trade-offs (`trade-off`)** and **pre-existing / cross-module issues (`pre-existing` / `cross-module`)** are recorded as non-blocking notes or surfaced to the user for a decision. Do not expand scope into unrelated modules or rewrite upstream trade-offs merely to force unanimous `PASS`.
- If reviewers flag an oversized or multi-topic diff, prefer splitting the batch rather than layering more fixes and context-stripped re-reviews onto the same diff.

Report the overall judgment, blocking regressions, non-blocking trade-offs / follow-ups, and validation still needed. When a disagreement affects the decision, show each side's evidence and what would resolve it. Disclose a failed or incomplete review and exclude partial output from the first-round conclusions.

If a follow-up needs the host's or another reviewer's judgment as input, label it as a follow-up and preserve the independent assessments.
