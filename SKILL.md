---
name: cross-review
description: Independently assess proposals and code changes with a second CLI reviewer. Use for cross review, 交叉 review, 交叉评审, or a requested second opinion on risks, regressions, or alternatives.
---

# Cross Code Review

1. Select the user-specified scope, the current PR diff, or the available local diff, in that order. Use `--path` for an existing proposal file or specific source files. If there is no evidence to review, identify what is missing.
2. Give reviewers the same evidence: the selected diff or source, the user's original requirements, and relevant records. Save requirements stated in chat as verbatim text and pass original documents or excerpts with their source. Include relevant project rules, commit history, or test output as evidence when the reviewer needs them. Preserve the proposal's design rationale, constraints, and trade-offs even if the host wrote it. Exclude the host's assessment, risk ranking, preferred outcome, and leading questions.
3. Form the host's own assessment using [the evaluation guide](references/change-evaluation.md) before reading external findings. Keep it out of the reviewer inputs.
4. Run `scripts/run-cross-review.sh --repo <repo> --working` for working-tree changes. Use `--pr <number>`, `--staged`, `--base <ref>`, `--range <revset>`, or repeated `--path <relative-path>` for other scopes. Add `--evidence-file <file>` for each original source document or recorded result. By default a Codex host calls Claude Code and a Claude Code host calls Codex. Select the CLI with `--reviewer claude|codex`. Both default to `trae/deepseek-v4.1-flash` at high effort; set `CROSS_REVIEW_MODEL` for a per-run model override.
   - **Diff size and context discipline**: 40,000 bytes is the inline threshold, not a review limit. Split independent changes only. Keep callers, implementations, and shared contracts together. For larger diffs, read the full snapshot with read-only tools. Do not shrink context, raise the cap, or disable tools to force inline review.
   - **External reviewers (e.g. `agy`)**: Use `--dry-run` and give each fresh, read-only session `prompt_file` and any referenced `diff_snapshot` in `review_workdir`. Ensure it can read all non-inline sources. A successful dry run prepares inputs only; verify the external reviewer's completion and report separately.
   - **Built-in reviewers**: Require `assessment_status=success` in `run-summary.txt` before using `assessment.md`. On failure, inspect `assessor-run.log` and report the missing review. Success means a report was produced, not that coverage is complete or the change passed. Check coverage, evidence gaps, and verdict for every report, including timeout wrap-ups.
5. Use [the integration rules](references/integration.md) to verify findings, distinguish blockers from non-blocking notes, and report disagreements. Apply the evaluation guide's verdict rules without expanding scope just to reach unanimous `PASS`. Any follow-up that shares prior judgments is a separate round.

The helper uses the same evaluation guide to generate the reviewing instructions. `--dry-run` writes the input without starting a model. An empty diff exits with status `3` (`no_changes`). Outside Claude Code or Codex, select a built-in reviewer explicitly for a live run. Review artifacts stay outside the repository by default.
