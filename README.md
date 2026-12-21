# cross-review

Let Claude Code and Codex independently assess proposals and code changes. The first round uses source material and a fixed evaluation guide. The host compares its own assessment with the external findings afterward.

## Features

- Auto-detects the host agent and calls the opposite reviewer
- Supports staged changes, working tree diffs, revision ranges, branch-vs-base, GitHub PRs, and specific paths
- Captures a diff or selected files and allows focused read-only verification
- Resumes the exact headless reviewer session for follow-ups in the same parent conversation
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

# Review with Claude using the default timeouts
scripts/run-cross-review.sh --repo /path/to/repo --working --reviewer claude
```

Omit the timeout flags unless the user or task explicitly specifies a timeout. The defaults are 900 seconds for the review and 300 seconds for Claude's same-session wrap-up.

Supply original source material with `--evidence-file`. Save requirements stated in chat as verbatim text. Each evidence file must be text up to 100,000 bytes. The old `--context-file`, `--context-stdin`, and `--question` options exit with status `2` before starting a reviewer. `--dry-run` needs no reviewer and reports the prompt and diff paths for handoff. Run an external reviewer from the reported `review_workdir` or attach the referenced snapshot. For a live run from an unknown host CLI, select the reviewer explicitly.

Local diffs use 10 lines of context by default and filter lockfiles and generated files. Use `--diff-context` and `--include-generated` to override. Above 40,000 bytes, keep related changes together and read the full `diff_snapshot` with tools. Split only independent topics. Claude records progress in `claude-events.jsonl` and `claude-resume-events.jsonl`. For live runs, `assessment_status=success` in `run-summary.txt` means a report was produced. Check its coverage and [verdict](references/change-evaluation.md) separately.

## Follow-up reviews

Run the helper again with the current diff and evidence. It automatically uses the parent conversation ID from Codex (`CODEX_THREAD_ID`, then `CODEX_SESSION_ID`) or Claude Code (`CLAUDE_CODE_SESSION_ID`, then `CLAUDE_SESSION_ID`). The resolved repository path, reviewer CLI and model must also match. A follow-up can check earlier findings, but it is not a new independent review.

Each review runs in a new temporary working directory. Cross-directory resume was verified over three rounds each with Claude Code 2.1.295 (`--resume <id>`) and Codex CLI 0.177.3 (`exec … resume <id> -`).

Without a parent ID, each invocation is isolated. For a host that does not export an ID, pass the **same unique parent ID** on each call:

```bash
parent=$(uuidgen)  # once per parent conversation, not once per review
scripts/run-cross-review.sh --repo /path/to/repo --working --reviewer claude --host-session-id "$parent"
# After addressing feedback, submit the new snapshot:
scripts/run-cross-review.sh --repo /path/to/repo --working --reviewer claude --host-session-id "$parent"
```

Use `--fresh-session` to reset the current chain, for example when switching topics in the same repo. A missing or invalid saved session is not replaced by another conversation. If resume fails, inspect the log and reset explicitly. Each invocation needs its own empty output directory; `--dry-run` and empty diffs never update the session.

The summary records `session_mode` (`new`, `resumed`, or `isolated`), the session file when tracking is enabled, and the reviewer ID. Claude's `resume_attempted` refers only to its tools-disabled timeout wrap-up. A timed-out review with a confirmed session ID can be continued, but partial output is never a successful assessment.

Session access is serialized per key under `${XDG_STATE_HOME:-~/.local/state}/cross-code-review/sessions/`. Claude manages its own transcripts. For Codex, only the session transcripts persist across private CLI homes; configuration and credentials are copied afresh and removed with the temporary workspace. Transcripts can contain source and evidence. Resetting the ID does not delete prior history.

## Prerequisites

Path-based reviews require `realpath`. PR reviews require the GitHub `gh` CLI. Use a current version of an installed, authenticated reviewer CLI:

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`)
- [Codex](https://github.com/openai/codex) (`codex`)

Live reviews require Python 3. The Codex reviewer checks for `codex mcp list --json`, ephemeral execution, and the `skip_host_skill_discovery` feature. The Claude reviewer checks for `--safe-mode`. An incompatible CLI stops before sending review material.

Both built-in reviewers request `trae/deepseek-v4.1-flash` at high effort. Use a compatible gateway or set `CROSS_REVIEW_MODEL` for a single run. Codex uses the `trae_cli_proxy` provider for `trae/` models when defined, otherwise the configured provider. It copies routing, cached models and file-based auth when present from `CODEX_HOME` (default `~/.codex`) into a private temporary home. Both reviewers start in a fresh directory, removed on exit.

## License

MIT
