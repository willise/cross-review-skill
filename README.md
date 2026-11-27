# cross-review

Let Claude Code and Codex independently assess proposals and code changes. The first round uses source material and a fixed evaluation guide. The host compares its own assessment with the external findings afterward.

## Features

- Auto-detects the host agent and calls the opposite reviewer
- Supports staged changes, working tree diffs, revision ranges, branch-vs-base, GitHub PRs, and specific paths
- Captures a diff or selected files and allows focused read-only verification
- 15-minute default review budget and one 5-minute, tools-disabled Claude wrap-up in the same reviewer session after timeout
- Generates full audit artifacts (prompt, assessment, logs, summary)

## Installation

```bash
npx skills add willise/cross-review-skill
```

## Usage

In your coding agent, say:

```
cross review this change
```

Or run the script directly:

```bash
# Review staged changes
scripts/run-cross-review.sh --repo /path/to/repo --staged

# Review working tree with original requirements and recorded test output
scripts/run-cross-review.sh --repo /path/to/repo --working --evidence-file requirements.md --evidence-file test-results.txt

# Review a range
scripts/run-cross-review.sh --repo /path/to/repo --range 'main...HEAD'

# Review a branch or GitHub PR
scripts/run-cross-review.sh --repo /path/to/repo --base main
scripts/run-cross-review.sh --repo /path/to/repo --pr 123

# Review specific files
scripts/run-cross-review.sh --repo /path/to/repo --path src/foo.ts --path src/bar.ts

# Set the review and Claude wrap-up budgets
scripts/run-cross-review.sh --repo /path/to/repo --working --reviewer claude --timeout-seconds 900 --resume-timeout-seconds 300
```

Supply original source material with `--evidence-file`. Save requirements stated in chat as verbatim text. Each evidence file must be text up to 100,000 bytes. The old `--context-file`, `--context-stdin`, and `--question` options exit with status `2` before starting a reviewer. `--dry-run` needs no reviewer and reports the prompt and diff paths for handoff. Run an external reviewer from the reported `review_workdir` or attach the referenced snapshot. For a live run from an unknown host CLI, select the reviewer explicitly.

Local diffs use 10 lines of context by default and filter lockfiles and generated files. Use `--diff-context` and `--include-generated` to override, but avoid shrinking `--diff-context` to `0`/`1` to cram an oversized diff (>40KB) inline—prefer splitting the batch or letting the reviewer inspect `diff_snapshot` with tools. Claude records progress in `claude-events.jsonl` and `claude-resume-events.jsonl`. Check `assessment_status` in `run-summary.txt` before using the final report.

## Prerequisites

Path-based reviews require `realpath`. PR reviews require the GitHub `gh` CLI. Use a current version of an installed, authenticated reviewer CLI:

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`)
- [Codex](https://github.com/openai/codex) (`codex`)

Live reviews require Python 3. The Codex reviewer checks for `codex mcp list --json`, ephemeral execution, and the `skip_host_skill_discovery` feature. The Claude reviewer checks for `--safe-mode`. An incompatible CLI stops before sending review material.

Codex uses a private temporary home with copies of the configured routing, cached model list, and file-based auth when present. Its source is `CODEX_HOME` when set, otherwise `~/.codex`. An explicitly selected TRAE profile uses `trae/gpt-6.1-sol-max`; other profiles use their configured model. Both built-in reviewers use high effort and start in a fresh directory. The temporary directory is removed on exit.

## License

MIT
