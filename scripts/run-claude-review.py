#!/usr/bin/env python3
"""Capture review events and resume a timed-out Claude session once to wrap up."""

import argparse
import json
from pathlib import Path
import uuid

from review_process import REVIEW_MODEL, cli_help, run_attempt


REVIEW_EFFORT = "high"
# Read-only file access only: no Bash, since git/find/sed can all write.
READ_ONLY_TOOLS = "Read,Grep,Glob"


WRAP_UP = """The review time budget has expired. Continue this same session and
produce the final assessment now, using only evidence you already inspected.
Do not restart the review, run tools/tests, or request more files. Report confirmed
findings with locations, distinguish unresolved questions and unverified claims,
and explicitly state incomplete coverage. Use NEEDS FIX for a confirmed blocker;
otherwise use INCONCLUSIVE if any decision-critical evidence is missing. Never
infer PASS from a timeout.
"""


def final_result(events, session_id):
    """Only a successful terminal result counts, never partial assistant text."""
    result = None
    with events.open(encoding="utf-8", errors="replace") as source:
        for line in source:
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue  # Timeout can interrupt a JSON line.
            if isinstance(event, dict) and event.get("type") == "result":
                result = event
    if not result or result.get("session_id") != session_id:
        return None
    if result.get("subtype") != "success" or result.get("is_error") is not False:
        return None
    text = result.get("result")
    return text.strip() if isinstance(text, str) and text.strip() else None


def review(args):
    output = args.output_dir.resolve()
    log = output / "assessor-run.log"
    if "--safe-mode" not in cli_help(["claude"], args.workdir, log):
        with log.open("a") as errors:
            errors.write("Independent Claude review requires a Claude Code version with --safe-mode.\n")
        return 1
    session_id = str(uuid.uuid4())
    (output / "claude-session-id.txt").write_text(session_id + "\n")

    def record(**fields):
        with (output / "run-summary.txt").open("a") as summary:
            for key, value in fields.items():
                summary.write(f"{key}={value}\n")

    common = [
        "claude", "-p", "--output-format", "stream-json", "--verbose",
        "--include-partial-messages", "--model", REVIEW_MODEL,
        "--effort", REVIEW_EFFORT, "--disable-slash-commands", "--safe-mode",
        "--strict-mcp-config", "--permission-mode", "dontAsk",
    ]
    # --tools limits what exists; --allowedTools only skips prompts, so it is
    # never a sandbox on its own. dontAsk denies anything not pre-approved.
    command = common + [
        "--session-id", session_id, "--tools", READ_ONLY_TOOLS,
        "--allowedTools", READ_ONLY_TOOLS, "--add-dir", str(args.repo),
    ]
    events = output / "claude-events.jsonl"
    record(claude_session_id=session_id, claude_model=REVIEW_MODEL,
           claude_effort=REVIEW_EFFORT, claude_events=events)
    rc = run_attempt(command, args.workdir, args.prompt, events, log, args.timeout_seconds)
    record(initial_exit=rc, resume_attempted=int(rc == 124))
    if rc == 124:
        # Never use --continue (another concurrent review may be the latest).
        prompt = output / "resume-prompt.md"
        prompt.write_text(WRAP_UP)
        events = output / "claude-resume-events.jsonl"
        command = common + ["--resume", session_id, "--tools", ""]
        record(claude_resume_events=events)
        with log.open("a") as errors:
            errors.write(f"\nReview timed out; wrapping up session {session_id} with the same model.\n")
        rc = run_attempt(command, args.workdir, prompt, events, log, args.resume_timeout_seconds)
        record(resume_exit=rc)
    if rc != 0:
        return rc if rc > 0 else 128 - rc
    result = final_result(events, session_id)
    if result is None:
        with log.open("a") as errors:
            errors.write("No successful nonempty terminal result for this session; review is incomplete.\n")
        return 1
    args.assessment.write_text(result + "\n")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, required=True)
    parser.add_argument("--workdir", type=Path, required=True)
    parser.add_argument("--prompt", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--assessment", type=Path, required=True)
    parser.add_argument("--timeout-seconds", type=int, default=900)
    parser.add_argument("--resume-timeout-seconds", type=int, default=300)
    args = parser.parse_args()
    if args.timeout_seconds <= 0 or args.resume_timeout_seconds <= 0:
        parser.error("Timeouts must be positive.")
    return review(args)


if __name__ == "__main__":
    raise SystemExit(main())
