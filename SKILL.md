---
name: cross-review
description: Independently assess proposals and code changes with a second CLI reviewer. Use for cross review, 交叉 review, 交叉评审, or a requested second opinion on risks, regressions, or alternatives.
---

# Cross Code Review

1. Select the user-specified scope, the current PR diff, or the available local diff, in that order. Use `--path` for an existing proposal file or specific source files. If there is no evidence to review, identify what is missing.
2. Give reviewers the same evidence: the selected diff or source, the user's original requirements, and relevant records. Save requirements stated in chat as verbatim text and pass original documents or excerpts with their source. Include relevant project rules, commit history, or test output as evidence when the reviewer needs them. Keep the host's recommendation, analysis, risk ranking, preferred outcome, and leading questions out of the request. Preserve the proposal author's reasoning as part of the proposal under review.
3. Form the host's own assessment using [the evaluation guide](references/change-evaluation.md) before reading external findings. Keep it out of the reviewer inputs.
4. Run `scripts/run-cross-review.sh --repo <repo> --working` for working-tree changes. Use `--pr <number>`, `--staged`, `--base <ref>`, `--range <revset>`, or repeated `--path <relative-path>` for other scopes. Add `--evidence-file <file>` for each original source document or recorded result. By default a Codex host calls Claude Code and a Claude Code host calls Codex. Override with `--reviewer claude|codex`.
   - **Diff size and context discipline**: If the diff exceeds the 40KB inline threshold (`diff_inline=0`), treat that as a signal that the change batch should be split into smaller independent reviews—do **not** shrink `--diff-context` to `0` or `1`, raise the inline cap, or strip reviewer tools to cram an oversized diff into a blind inline prompt.
   - **External reviewers (e.g. `agy`)**: Use `--dry-run` and give each fresh session `prompt_file` and its referenced `diff_snapshot` (located in `review_workdir`). Keep the diff small enough for full inline context, or let the reviewer use its inspection tools to read `diff_snapshot` and nearby repository source (instructing it to stay read-only during review). Never force `agy` into blind, tools-disabled review over a low-context or truncated diff, which produces repeated missing-context `NEEDS FIX` loops.
   - Check `assessment_status` in `run-summary.txt` before using `assessment.md`. On failure, inspect `assessor-run.log` and report the missing review.
5. Use [the integration rules](references/integration.md) to verify findings, triage blockers (`regression`) from non-blocking notes (`trade-off`, `pre-existing` / `cross-module`), and report disagreements without expanding scope into unrelated files just to reach unanimous `PASS`. Any follow-up that shares prior judgments is a separate round.

The helper uses the same evaluation guide to generate the reviewing instructions. `--dry-run` writes the input without starting a model. An empty diff exits with status `3` (`no_changes`). Outside Claude Code or Codex, select a built-in reviewer explicitly for a live run. Review artifacts stay outside the repository by default.
