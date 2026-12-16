#!/usr/bin/env python3
"""Run a read-only Codex review with a fresh, isolated CLI configuration."""

import argparse
import json
import os
from pathlib import Path
import shutil
import time

from review_process import REVIEW_MODEL, cli_help, run_attempt
from review_session import add_session_options, reviewer_session, read_events


FEATURES = ("hooks", "memories", "plugins", "apps", "skip_host_skill_discovery",
            "external_agent_memory_import", "multi_agent", "multi_agent_v2", "goals")


def apply_config(command, overrides):
    for key, value in overrides.items():
        command.extend(["-c", f"{key}={value}"])


def enabled_servers(inventory):
    servers = json.loads(inventory.read_text())
    if not isinstance(servers, list) or any(
        not isinstance(server, dict) or not isinstance(server.get("name"), str)
        or not isinstance(server.get("enabled"), bool) for server in servers
    ):
        raise ValueError("Unexpected Codex MCP inventory.")
    return [server["name"] for server in servers if server["enabled"]]


def review(args, session):
    start = time.monotonic()
    log = args.output_dir / "assessor-run.log"
    home = args.workdir / "codex-home"
    home.mkdir(mode=0o700)
    for name in ("config.toml", "auth.json", "models_cache.json"):
        source = args.source_home / name
        if source.is_file():
            shutil.copyfile(source, home / name)
    env = dict(os.environ, CODEX_HOME=str(home))

    def fail(message):
        with log.open("a") as errors:
            errors.write(message + "\n")
        return 1

    def run_preflight(command, output):
        remaining = args.timeout_seconds - (time.monotonic() - start)
        if remaining <= 0:
            return 124
        return run_attempt(command, args.workdir, None, output, log, remaining, env)

    exec_help = cli_help(["codex", "exec"], args.workdir, log, env)
    mcp_help = cli_help(["codex", "mcp", "list"], args.workdir, log, env)
    if "--ephemeral" not in exec_help or "--json" not in mcp_help:
        return fail("Independent Codex review requires codex exec --ephemeral and codex mcp list --json.")

    flags = args.workdir / "features.txt"
    rc = run_preflight(["codex", "features", "list"], flags)
    if rc != 0:
        return rc
    feature_names = {line.split()[0] for line in flags.read_text().splitlines() if line.strip()}
    if "skip_host_skill_discovery" not in feature_names:
        return fail("Independent Codex review requires support for skip_host_skill_discovery.")

    role = args.workdir / "reviewer.md"
    role.write_text("You are an independent reviewer. Evaluate the evidence and work read-only.\n")
    config = {
        "project_doc_max_bytes": "0", "web_search": '"disabled"', "notify": "[]",
        "model_reasoning_effort": '"high"', "developer_instructions": '""',
        "model_instructions_file": json.dumps(str(role), ensure_ascii=False),
    }
    for feature in FEATURES:
        if feature in feature_names:
            config[f"features.{feature}"] = "true" if feature == "skip_host_skill_discovery" else "false"

    inventory = args.workdir / "mcp.json"
    mcp = ["codex", "mcp", "list", "--json"]
    apply_config(mcp, config)
    rc = run_preflight(mcp, inventory)
    if rc != 0:
        return rc
    try:
        enabled = enabled_servers(inventory)
    except ValueError:
        return fail("Unexpected Codex MCP inventory.")
    if enabled:
        removal_output = args.workdir / "mcp-remove.txt"
        for name in enabled:
            # CODEX_HOME is private. The CLI handles names that are not dotted config keys.
            rc = run_preflight(["codex", "mcp", "remove", "--", name], removal_output)
            if rc != 0:
                return rc if rc == 124 else fail("Could not remove an enabled MCP server from the reviewer configuration.")
        rc = run_preflight(mcp, inventory)
        if rc != 0:
            return rc
        try:
            if enabled_servers(inventory):
                return fail("An MCP server is still enabled in the reviewer configuration.")
        except ValueError:
            return fail("Unexpected Codex MCP inventory.")

    command = ["codex", "-a", "never", "exec", "--skip-git-repo-check", "-s", "read-only"]
    if session.directory:
        if "--json" not in exec_help:
            return fail("Session reuse requires codex exec --json.")
        # Keep only the rollouts. Never persist the copied auth, config or MCP inventory.
        history = session.directory / "sessions"
        history.mkdir(mode=0o700, exist_ok=True)
        (home / "sessions").symlink_to(history, target_is_directory=True)
        command.extend(["-C", str(args.workdir.resolve())])
    else:
        command.append("--ephemeral")
    if "--json" in exec_help:
        command.append("--json")
        events = args.output_dir / "codex-events.jsonl"
    else:
        events = args.output_dir / "codex-stdout.log"
    command.extend(["-m", REVIEW_MODEL])
    # A TRAE reviewer may run under a host that normally uses another provider.
    settings = home / "config.toml"
    if REVIEW_MODEL.startswith("trae/") and settings.is_file():
        if any(line.strip().startswith("[model_providers.trae_cli_proxy]")
               for line in settings.read_text().splitlines()):
            config["model_provider"] = '"trae_cli_proxy"'
    session.record(codex_model=REVIEW_MODEL, codex_output=events)
    apply_config(command, config)
    command.extend(["-o", str(args.assessment)])
    if session.previous:
        command.extend(["resume", session.previous])
    command.append("-")
    remaining = args.timeout_seconds - (time.monotonic() - start)
    if remaining <= 0:
        return 124
    rc = run_attempt(command, args.workdir, args.prompt, events, log, remaining, env)
    if session.directory and rc in (0, 124):
        current = next((e.get("thread_id") for e in read_events(events) if e.get("type") == "thread.started"), None)
        try:
            session.save(current)
        except ValueError:
            return rc or fail("Missing or mismatched Codex thread ID. Use --fresh-session to reset.")
        session.record(codex_session_id=current)
    return rc if rc >= 0 else 128 - rc


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    add_session_options(parser)
    parser.add_argument("--repo", type=Path, required=True)
    for name in ("source-home", "workdir", "prompt", "output-dir", "assessment"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--timeout-seconds", type=int, required=True)
    args = parser.parse_args()
    with reviewer_session(args, "codex") as session:
        return review(args, session)


if __name__ == "__main__":
    raise SystemExit(main())
