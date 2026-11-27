---
name: cross-review
description: Independently assess proposals and code changes with a second CLI reviewer. Use for cross review, 交叉 review, 交叉评审, or a requested second opinion on risks, regressions, or alternatives.
---

# Cross Code Review

1. Select the user-specified scope, the current PR diff, or the available local diff, in that order. Use `--path` for an existing proposal file or specific source files. If there is no evidence to review, identify what is missing.
2. Give reviewers the same evidence: the selected diff or source, the user's original requirements, and relevant records. Save requirements stated in chat as verbatim text and pass original documents or excerpts with their source. Include relevant project rules, commit history, or test output as evidence when the reviewer needs them. Keep the host's recommendation, analysis, risk ranking, preferred outcome, and leading questions out of the request. Preserve the proposal author's reasoning as part of the proposal under review.
3. Form the host's own assessment using [the evaluation guide](references/change-evaluation.md) before reading external findings. Keep it out of the reviewer inputs.
4. Run `scripts/run-cross-review.sh --repo <repo> --working` for working-tree changes. Use `--pr <number>`, `--staged`, `--base <ref>`, `--range <revset>`, or repeated `--path <relative-path>` for other scopes. Add `--evidence-file <file>` for each original source document or recorded result. By default a Codex host calls Claude Code and a Claude Code host calls Codex. Override with `--reviewer claude|codex`. For another requested reviewer, use `--dry-run` and give each fresh, read-only session `prompt_file` and its referenced `diff_snapshot`, if any. The reported `review_workdir` contains that snapshot. Check `assessment_status` in `run-summary.txt` before using `assessment.md`. On failure, inspect `assessor-run.log` and report the missing review.
5. Use [the integration rules](references/integration.md) to verify findings and report disagreements. Any follow-up that shares prior judgments is a separate round.

The helper uses the same evaluation guide to generate the reviewing instructions. `--dry-run` writes the input without starting a model. An empty diff exits with status `3` (`no_changes`). Outside Claude Code or Codex, select a built-in reviewer explicitly for a live run. Review artifacts stay outside the repository by default.
