#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# Usage
# ============================================================

usage() {
  cat <<'EOF'
Usage:
  run-cross-review.sh --repo <path> [--output-dir <path>] [--reviewer auto|codex|claude] [--host-session-id ID] [--fresh-session] [--evidence-file <path> ...] [--timeout-seconds <n>] [--resume-timeout-seconds <n>] [--diff-context <n>] [--include-generated] (--staged | --working | --range <revset> | --base <ref> | --pr <number> | --path <path> [--path <path> ...]) [--dry-run]

Defaults: 900 seconds for the review, a separate 300 seconds for one Claude
same-session wrap-up, and 10 lines of diff context. Lockfiles and generated
files are filtered by default. An empty diff exits with status 3.
Omit timeout flags unless the user or task explicitly specifies a timeout.
Reviews resume within a host session, repository, reviewer and model.
Use --fresh-session to start a new chain or --host-session-id ID to identify
the parent when its CLI does not export a stable session ID.

Examples:
  run-cross-review.sh --repo /path/to/repo --staged
  run-cross-review.sh --repo /path/to/repo --working --reviewer claude --evidence-file test-results.txt
  run-cross-review.sh --repo /path/to/repo --range 'main...HEAD' --reviewer codex
  run-cross-review.sh --repo /path/to/repo --pr 123
  run-cross-review.sh --repo /path/to/repo --path src/foo.ts --path src/bar.ts
EOF
}

# ============================================================
# Helpers
# ============================================================

validate_positive_integer() {
  local value="$1" label="$2"
  if [[ ! "$value" =~ ^[0-9]+$ || "$value" -le 0 ]]; then
    echo "$label must be a positive integer." >&2; exit 1
  fi
}

# ============================================================
# Host / reviewer detection
# ============================================================

detect_host_reviewer() {
  if [[ -n "${CODEX_THREAD_ID:-}" || -n "${CODEX_SESSION_ID:-}" || -n "${CODEX_CI:-}" ]]; then
    printf 'codex'; return
  fi
  if [[ -n "${CLAUDECODE:-}" || -n "${CLAUDE_CODE_ENTRYPOINT:-}" || -n "${CLAUDE_CODE_SESSION_ID:-}" || -n "${CLAUDE_SESSION_ID:-}" ]]; then
    printf 'claude'; return
  fi
  printf 'unknown'
}

resolve_target_reviewer() {
  local requested="$1"
  if [[ "$requested" != "auto" ]]; then printf '%s' "$requested"; return; fi
  local host; host="$(detect_host_reviewer)"
  case "$host" in
    codex) printf 'claude' ;;
    claude) printf 'codex' ;;
    *) printf 'Cannot determine the host CLI. Specify --reviewer claude or --reviewer codex.\n' >&2; return 1 ;;
  esac
}

resolve_codex_home() {
  printf '%s' "${CODEX_HOME:-$HOME/.codex}"
}

resolve_output_root() {
  case "$1" in
    claude) printf '%s' "$HOME/.claude/file-history/cross-code-review" ;;
    codex)  printf '%s' "$(resolve_codex_home)/tmp/cross-code-review" ;;
    *)      printf '%s' "${XDG_STATE_HOME:-$HOME/.local/state}/cross-code-review" ;;
  esac
}

# ============================================================
# Diff generation (one function per mode)
# ============================================================

# Lockfiles, vendored and generated files add noise without review value.
build_pathspec() {
  pathspec=(.)
  [[ "$include_generated" -eq 1 ]] && return 0
  local pattern
  for pattern in '*.lock' package-lock.json pnpm-lock.yaml go.sum '*.min.js' '*.min.css' \
                 '*.map' '*.pb.go' '*_pb2.py' '*_pb2_grpc.py' 'vendor/**' 'node_modules/**'; do
    pathspec+=(":(glob,exclude)**/$pattern")
  done
}

git_diff() {
  git -C "$repo_abs" diff --no-ext-diff --no-textconv -U"$diff_context" "$@"
}

generate_diff_staged() {
  diff_file="$output_dir/staged.diff"
  git_diff --cached -- "${pathspec[@]}" >"$diff_file"
  scope_note="Staged changes compared with HEAD. Use the captured diff for changed lines."
}

generate_diff_working() {
  diff_file="$output_dir/working.diff"
  (
    cd "$repo_abs"
    local base untracked rc relpath size
    base="$(git rev-parse --verify HEAD 2>/dev/null)" || base="$(git hash-object -t tree /dev/null)"
    git_diff "$base" -- "${pathspec[@]}" >"$diff_file"
    untracked="$output_dir/untracked-paths"
    git ls-files --others --exclude-standard -z -- "${pathspec[@]}" >"$untracked"
    while IFS= read -r -d '' relpath; do
      [[ "$repo_abs/$relpath" != "$output_dir/"* ]] || continue
      if [[ -f "$relpath" && ! -L "$relpath" ]]; then
        size="$(wc -c <"$relpath" | tr -d '[:space:]')"
        if [[ "$size" -gt "$untracked_max_bytes" ]]; then
          printf '%q (untracked, %s bytes)\n' "$relpath" "$size" >>"$skipped_file"
          continue
        fi
      fi
      rc=0
      git diff --no-index --no-ext-diff --no-textconv -U"$diff_context" -- /dev/null "$relpath" >>"$diff_file" || rc=$?
      [[ "$rc" -le 1 ]] || return "$rc"
    done <"$untracked"
    unlink "$untracked"
  )
  scope_note="Working-tree changes compared with the current base, including untracked files."
}

generate_diff_range() {
  diff_file="$output_dir/range.diff"
  git_diff "$range_spec" -- "${pathspec[@]}" >"$diff_file"
  scope_note="Captured changes for git range '$range_spec'. The live checkout may differ from the compared revisions."
}

# Prefer a local diff (context lines + generated-file filter); fall back to
# `gh pr diff` when the PR head or base is not available locally.
generate_diff_pr() {
  command -v gh >/dev/null 2>&1 || { echo "--pr requires the gh CLI." >&2; exit 1; }
  diff_file="$output_dir/pr.diff"
  local meta base head
  meta="$(cd "$repo_abs" && gh pr view "$pr_number" --json baseRefOid,headRefOid --jq '.baseRefOid + " " + .headRefOid' 2>/dev/null)" || meta=""
  base="${meta%% *}" head="${meta##* }"
  if [[ "$base" =~ ^[0-9a-fA-F]+$ && "$head" =~ ^[0-9a-fA-F]+$ ]] \
     && git -C "$repo_abs" cat-file -e "$base^{commit}" 2>/dev/null \
     && git -C "$repo_abs" cat-file -e "$head^{commit}" 2>/dev/null; then
    range_spec="$base...$head"
    git_diff "$range_spec" -- "${pathspec[@]}" >"$diff_file"
    scope_note="Captured pull request #$pr_number diff for range '$range_spec'."
  else
    ( cd "$repo_abs" && gh pr diff "$pr_number" ) >"$diff_file"
    pr_diff_fallback=1
    scope_note="Captured pull request #$pr_number diff from gh (default context, unfiltered)."
  fi
}

generate_diff_paths() {
  : >"$path_list_file"
  local total_bytes=0 can_inline=1
  local p abs sz
  for p in "${review_paths[@]}"; do
    if [[ "$p" == /* || "$p" == *$'\n'* ]] ||
       ! abs="$(realpath "$repo_abs/$p")" ||
       [[ ( "$abs" != "$repo_abs" && "$abs" != "${repo_abs%/}/"* ) || ( ! -f "$abs" && ! -d "$abs" ) ]]; then
      printf 'Review paths must name a file or directory inside the repository: %s\n' "$p" >&2
      return 1
    fi
    printf '%s\n' "$p" >>"$path_list_file"
    if [[ "$can_inline" -eq 1 ]]; then
      if [[ ! -f "$abs" ]]; then
        can_inline=0
      else
        sz="$(wc -c <"$abs" | tr -d '[:space:]')"
        total_bytes=$((total_bytes + sz))
        [[ "$total_bytes" -gt "$inline_path_max_bytes" ]] && can_inline=0
      fi
    fi
  done
  if [[ "$can_inline" -eq 1 ]]; then
    : >"$path_contents_file"
    for p in "${review_paths[@]}"; do
      printf '### %s\n\n```\n' "$p" >>"$path_contents_file"
      /bin/cat "$repo_abs/$p" >>"$path_contents_file"
      printf '\n```\n\n' >>"$path_contents_file"
    done
    path_contents_inline=1
  fi
  scope_note="Review the requested paths. Open nearby source or tests only to verify a finding about those paths."
}

# ============================================================
# Prompt generation
# ============================================================

generate_prompt() {
  {
    cat <<EOF
# Cross Proposal Review Prompt

You are the external reviewer in a proposal-review and change-assessment workflow.

## Repository

$repo_abs

The review process may start outside the repository. Resolve source paths
from this repository root. Read any separately named snapshot from the
review working directory.

Treat this request and its current snapshot as authoritative. If this is a
follow-up, recheck earlier findings against the new evidence, distinguish
resolved issues from remaining ones, and produce a self-contained assessment.

EOF
    /bin/cat "$evaluation_guide_file"
    printf '\n## Scope\n\n%s\n\n' "$scope_note"
    if [[ -n "$diff_file" ]]; then
      if [[ "$diff_inline" -eq 1 ]]; then
        printf '## Diff Snapshot\n\n'
        sed 's/^/    /' "$diff_file"
        printf '\n\n'
      else
        printf '## Diff Snapshot\n\nRead `./%s` in the review working directory (or the attached file with that name).\n\n' "${diff_file##*/}"
      fi
    else
      printf '## Requested Paths (relative to the repository)\n\n'
      sed 's/^/    /' "$path_list_file"
      printf '\n'
      if [[ "$path_contents_inline" -eq 1 ]]; then
        printf '## Requested Path Contents\n\n'
        sed 's/^/    /' "$path_contents_file"
        printf '\n'
      fi
    fi
    if [[ -n "$diff_file" && "$pr_diff_fallback" -eq 0 && ( "$include_generated" -eq 0 || -s "$skipped_file" ) ]]; then
      printf '## Scope Exclusions\n\n'
      if [[ "$include_generated" -eq 0 ]]; then
        printf -- '- Lockfiles, vendored and generated files are filtered.\n'
      fi
      if [[ -s "$skipped_file" ]]; then
        sed 's/^/    /' "$skipped_file"
      fi
      printf '\n'
    fi
    local evidence
    for evidence in ${evidence_files[@]+"${evidence_files[@]}"}; do
      printf '## Source Material\n\n'
      printf 'Source: %s\n\n' "${evidence##*/}" | sed 's/^/    /'
      sed 's/^/    /' <"$evidence"
      printf '\n\n'
    done
  } >"$prompt_file"
}

# ============================================================
# Reviewer invocation
# ============================================================

invoke_codex() {
  exec env -u CODEX_THREAD_ID -u CODEX_SESSION_ID -u CODEX_CI python3 "$script_dir/run-codex-review.py" \
    --repo "$repo_abs" --host-session-id "$host_session" --fresh-session "$fresh_session" \
    --source-home "$(resolve_codex_home)" --workdir "$review_dir" \
    --prompt "$prompt_file" --output-dir "$output_dir" --assessment "$pending_assessment" \
    --timeout-seconds "$timeout_seconds"
}

invoke_claude() {
  exec env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_SESSION_ID -u CLAUDE_CODE_SESSION_ID CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 \
    python3 "$script_dir/run-claude-review.py" --repo "$repo_abs" --workdir "$review_dir" \
    --host-session-id "$host_session" --fresh-session "$fresh_session" \
    --prompt "$prompt_file" --output-dir "$output_dir" --assessment "$pending_assessment" \
    --timeout-seconds "$timeout_seconds" --resume-timeout-seconds "$resume_timeout_seconds"
}

# ============================================================
# Failure / summary helpers
# ============================================================

write_failure_artifacts() {
  local status="$1" reason="$2"
  if grep -q '[^[:space:]]' "$pending_assessment" 2>/dev/null; then
    mv -- "$pending_assessment" "$output_dir/assessment.partial.md"
  fi
  printf '\n[run-cross-review] reviewer=%s\n[run-cross-review] status=%s\n[run-cross-review] reason=%s\n' \
    "$target_reviewer" "$status" "$reason" >>"$assessment_log"
}

write_summary() {
  local -a pairs=(
    "repo=$repo_abs"
    "mode=$mode"
    "target_reviewer=$target_reviewer"
    "timeout_seconds=$timeout_seconds"
    "resume_timeout_seconds=$resume_timeout_seconds"
    "diff_context=$diff_context"
    "include_generated=$include_generated"
    "diff_bytes=$diff_bytes"
    "diff_inline=$diff_inline"
    "diff_snapshot=$diff_file"
  )
  [[ -n "$range_spec" ]] && pairs+=("range=$range_spec")
  [[ -n "$pr_number" ]] && pairs+=("pr=$pr_number")
  [[ "$target_reviewer" == "codex" ]] && pairs+=("codex_effort=high")
  pairs+=(
    "prompt=$prompt_file"
    "assessment=$assessment_file"
    "reviewer_file=$reviewer_file"
    "assessment_log=$assessment_log"
  )
  printf '%s\n' "${pairs[@]}" >"$summary_file"
  local evidence
  for evidence in ${evidence_files[@]+"${evidence_files[@]}"}; do
    printf 'evidence_file=%q\n' "$evidence" >>"$summary_file"
  done
}

# ============================================================
# Argument parsing
# ============================================================

repo="" output_dir="" mode="" range_spec="" reviewer="auto"
host_session="" fresh_session=0
timeout_seconds=900 resume_timeout_seconds=300
pr_number="" pr_diff_fallback=0 diff_context=10 include_generated=0 untracked_max_bytes=100000
dry_run=0 inline_diff_max_bytes=40000 inline_path_max_bytes=40000 evidence_max_bytes=100000
declare -a review_paths=() evidence_files=()

select_scope() {
  if [[ -n "$mode" && ! ( "$mode" == "paths" && "$1" == "paths" ) ]]; then
    printf 'Select one review scope: --staged, --working, --range, --base, --pr, or --path.\n' >&2
    exit 1
  fi
  mode="$1"
}

while (($# > 0)); do
  case "$1" in
    --repo|--output-dir|--reviewer|--host-session-id|--evidence-file|--timeout-seconds|--resume-timeout-seconds|--diff-context|--range|--base|--pr|--path)
      if [[ -z "${2:-}" || "$2" == --* ]]; then
        printf 'Missing value for %s\n' "$1" >&2
        exit 1
      fi
      ;;
  esac
  case "$1" in
    --repo)            repo="${2:-}";            shift 2 ;;
    --output-dir)      output_dir="${2:-}";      shift 2 ;;
    --reviewer)        reviewer="${2:-}";        shift 2 ;;
    --host-session-id) host_session="explicit:$2"; shift 2 ;;
    --fresh-session)   fresh_session=1; shift ;;
    --evidence-file)   evidence_files+=("${2:-}"); shift 2 ;;
    --context-file|--context-stdin|--question)
      printf '%s is unavailable for independent review. Pass original source material with --evidence-file.\n' "$1" >&2
      exit 2 ;;
    --timeout-seconds) timeout_seconds="${2:-}"; shift 2 ;;
    --resume-timeout-seconds) resume_timeout_seconds="$2"; shift 2 ;;
    --diff-context)    diff_context="$2"; shift 2 ;;
    --include-generated) include_generated=1; shift ;;
    --base)            select_scope range; range_spec="$2...HEAD"; shift 2 ;;
    --pr)              select_scope pr; pr_number="$2"; shift 2 ;;
    --staged)          select_scope staged;      shift ;;
    --working)         select_scope working;     shift ;;
    --range)           select_scope range; range_spec="$2"; shift 2 ;;
    --path)            select_scope paths; review_paths+=("$2"); shift 2 ;;
    --dry-run)         dry_run=1; shift ;;
    -h|--help)         usage; exit 0 ;;
    *)                 echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

# ============================================================
# Validation
# ============================================================

case "$reviewer" in auto|codex|claude) ;; *) echo "Unsupported reviewer target: $reviewer" >&2; exit 1 ;; esac
[[ -z "$repo" || -z "$mode" ]]                    && { usage >&2; exit 1; }
[[ "$mode" == "range" && ( -z "$range_spec" || "$range_spec" == -* ) ]] && { echo "--range requires a revision range." >&2; exit 1; }
[[ "$mode" == "paths" && "${#review_paths[@]}" -eq 0 ]] && { echo "--path mode requires at least one path." >&2; exit 1; }
validate_positive_integer "$timeout_seconds" "--timeout-seconds"
validate_positive_integer "$resume_timeout_seconds" "--resume-timeout-seconds"
[[ "$mode" != "pr" ]] || validate_positive_integer "$pr_number" "--pr"
[[ "$diff_context" =~ ^[0-9]+$ ]] || { echo "--diff-context must be a non-negative integer." >&2; exit 1; }
if (( diff_context < 3 )); then
  printf 'Warning: --diff-context %s strips surrounding context; keep the default context and split only independent topics.\n' "$diff_context" >&2
fi
for evidence in ${evidence_files[@]+"${evidence_files[@]}"}; do
  [[ -f "$evidence" && -r "$evidence" && -s "$evidence" ]] || { printf 'Evidence file must be a nonempty readable file: %s\n' "$evidence" >&2; exit 1; }
  size="$(wc -c <"$evidence" | tr -d '[:space:]')"
  if ((size > evidence_max_bytes)) || ! LC_ALL=C grep -Iq . <"$evidence"; then
    printf 'Evidence must be text up to %s bytes. Pass a verbatim excerpt of %s.\n' "$evidence_max_bytes" "$evidence" >&2
    exit 2
  fi
done

# ============================================================
# Resolve paths and settings
# ============================================================

repo_abs="$(cd -- "$repo" && pwd -P)"
if [[ -z "$host_session" ]]; then
  if [[ -n "${CODEX_THREAD_ID:-${CODEX_SESSION_ID:-}}" ]]; then
    host_session="codex:${CODEX_THREAD_ID:-$CODEX_SESSION_ID}"
  elif [[ -n "${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}" ]]; then
    host_session="claude:${CLAUDE_CODE_SESSION_ID:-$CLAUDE_SESSION_ID}"
  fi
fi
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cross_skill_dir="$(cd "$(/usr/bin/dirname "$script_dir")" && pwd)"
evaluation_guide_file="$cross_skill_dir/references/change-evaluation.md"
if [[ "$dry_run" -eq 1 && "$reviewer" == "auto" ]]; then
  target_reviewer=none
else
  target_reviewer="$(resolve_target_reviewer "$reviewer")"
fi

[[ ! -f "$evaluation_guide_file" ]] && { echo "Required change-evaluation guide is missing." >&2; exit 1; }
if [[ "$dry_run" -eq 0 ]]; then
  command -v "$target_reviewer" >/dev/null 2>&1 || { echo "Missing required CLI: $target_reviewer" >&2; exit 1; }
  command -v python3 >/dev/null 2>&1 || { echo "Python 3 is required for live reviews." >&2; exit 1; }
fi

umask 077
if [[ -z "$output_dir" ]]; then
  output_root="$(resolve_output_root "$target_reviewer")"
  /bin/mkdir -p -- "$output_root"
  output_dir="$(mktemp -d "$output_root/review.XXXXXXXX")"
else
  /bin/mkdir -p -- "$output_dir"
  [[ -z "$(ls -A -- "$output_dir")" ]] || { echo "Use an empty --output-dir for each review." >&2; exit 1; }
fi
output_dir="$(cd -- "$output_dir" && pwd -P)"

# ============================================================
# Artifact paths
# ============================================================

diff_file="" diff_bytes=0 diff_inline=0 path_contents_inline=0 scope_note=""
path_list_file="$output_dir/review-paths.txt"
path_contents_file="$output_dir/path-contents.md"
prompt_file="$output_dir/prompt.md"
assessment_file="$output_dir/assessment.md"
assessment_log="$output_dir/assessor-run.log"
reviewer_file="$output_dir/reviewer.txt"
summary_file="$output_dir/run-summary.txt"
skipped_file="$output_dir/skipped-files.txt"
: >"$skipped_file"

# ============================================================
# Generate diff / paths
# ============================================================

build_pathspec
"generate_diff_${mode}"

if [[ -n "$diff_file" ]]; then
  diff_bytes="$(wc -c <"$diff_file" | tr -d '[:space:]')"
  if [[ "$diff_bytes" -eq 0 ]]; then
    write_summary
    printf 'assessment_status=no_changes\nassessment_reason=The %s diff is empty after filtering.\n' "$mode" >>"$summary_file"
    echo "No changes to review in $mode mode." >&2
    if [[ "$include_generated" -eq 0 ]]; then
      echo "Lockfiles/generated files were filtered; pass --include-generated to keep them." >&2
    fi
    exit 3
  fi
  if [[ "$diff_bytes" -le "$inline_diff_max_bytes" ]]; then
    diff_inline=1
  else
    printf 'Note: diff (%s bytes) exceeds the %s-byte inline threshold; keep related changes together and give reviewers read-only access to the full snapshot and source. Split only independent topics.\n' "$diff_bytes" "$inline_diff_max_bytes" >&2
  fi
fi

# ============================================================
# Generate prompt + write summary
# ============================================================

generate_prompt
printf '%s\n' "$target_reviewer" >"$reviewer_file"
write_summary

# ============================================================
# Dry-run exit
# ============================================================

if [[ "$dry_run" -eq 1 ]]; then
  printf 'dry_run=true\n' >>"$summary_file"
  printf 'target_reviewer=%s\nprompt_file=%s\nsummary_file=%s\ndiff_snapshot=%s\nreview_workdir=%s\n' \
    "$target_reviewer" "$prompt_file" "$summary_file" "$diff_file" "$output_dir"
  exit 0
fi

# ============================================================
# Run reviewer
# ============================================================

review_dir="$(mktemp -d "${TMPDIR:-/tmp}/cross-review-session.XXXXXXXX")"
pending_assessment="$review_dir/assessment.md"
cleanup_review_dir() {
  # review_dir is the private directory created by mktemp above.
  find "$review_dir" -depth -delete
}
trap cleanup_review_dir EXIT
review_pid=""
cancel_review() {
  local status="$1"
  trap '' INT TERM
  if [[ -n "$review_pid" ]]; then
    kill -TERM "$review_pid" 2>/dev/null || true
    wait "$review_pid" 2>/dev/null || true
  fi
  exit "$status"
}
trap 'cancel_review 130' INT
trap 'cancel_review 143' TERM
if [[ -n "$diff_file" && "$diff_inline" -eq 0 ]]; then
  cp -- "$diff_file" "$review_dir/${diff_file##*/}"
fi

{
  printf '[run-cross-review] target_reviewer=%s\n' "$target_reviewer"
  printf '[run-cross-review] timeout_seconds=%s\n' "$timeout_seconds"
  printf '[run-cross-review] diff_inline=%s\n' "$diff_inline"
} >"$assessment_log"

assessment_exit=0
"invoke_${target_reviewer}" &
review_pid=$!
wait "$review_pid" || assessment_exit=$?
review_pid=""

# ============================================================
# Evaluate result
# ============================================================

assessment_status="success"
assessment_reason=""

if [[ "$assessment_exit" -eq 124 ]]; then
  assessment_status="timeout"
  assessment_reason="Reviewer exceeded ${timeout_seconds}s before producing a complete result."
  if [[ "$target_reviewer" == "claude" ]] && grep -qx 'resume_attempted=1' "$summary_file"; then
    assessment_reason="Claude exceeded the ${timeout_seconds}s review and ${resume_timeout_seconds}s wrap-up limits."
  fi
elif [[ "$assessment_exit" -eq 137 ]]; then
  assessment_status="killed"
  assessment_reason="Reviewer was killed, possibly after exceeding ${timeout_seconds}s and ignoring SIGTERM."
elif [[ "$assessment_exit" -ne 0 ]]; then
  assessment_status="command_failed"
  assessment_reason="Reviewer command exited with code ${assessment_exit}."
elif ! grep -q '[^[:space:]]' "$pending_assessment" 2>/dev/null; then
  assessment_status="empty_output"
  assessment_reason="Reviewer exited successfully but produced no assessment output."
  assessment_exit=1
fi

if [[ "$assessment_status" == "success" ]]; then
  mv -- "$pending_assessment" "$assessment_file"
else
  write_failure_artifacts "$assessment_status" "$assessment_reason"
fi

printf 'assessment_exit=%s\nassessment_status=%s\nassessment_reason=%s\n' \
  "$assessment_exit" "$assessment_status" "$assessment_reason" >>"$summary_file"

printf 'target_reviewer=%s\nprompt_file=%s\nsummary_file=%s\nassessment_file=%s\nreviewer_file=%s\nassessment_log=%s\n' \
  "$target_reviewer" "$prompt_file" "$summary_file" "$assessment_file" "$reviewer_file" "$assessment_log"
if [[ -f "$output_dir/assessment.partial.md" ]]; then
  printf 'partial_assessment_file=%s\n' "$output_dir/assessment.partial.md"
fi

if [[ "$assessment_exit" -eq 3 ]]; then
  exit 1
fi
exit "$assessment_exit"
