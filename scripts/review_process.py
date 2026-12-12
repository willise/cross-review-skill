"""Run a review command with bounded lifetime and isolated output."""

from pathlib import Path
import os
import signal
import subprocess
from tempfile import TemporaryFile


REVIEW_MODEL = os.environ.get("CROSS_REVIEW_MODEL") or "trae/deepseek-v4.1-flash"


def cli_help(command, workdir, log, env=None):
    with open(os.devnull, "rb") as source, TemporaryFile() as output, log.open("ab") as errors:
        try:
            rc = run_command(command + ["--help"], workdir, source, output, errors, 10, env)
        except OSError as error:
            errors.write(f"Could not inspect CLI capabilities: {error}\n".encode())
            return ""
        if rc != 0:
            return ""
        output.seek(0)
        return output.read().decode("utf-8", errors="replace")


def stop_group(process):
    """Stop the reviewer and its tool children before returning."""
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass
    # The leader may have exited while a tool child remains alive.
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    process.wait()


def run_attempt(command, workdir, prompt, events, log, seconds, env=None):
    source_path = prompt if prompt is not None else Path(os.devnull)
    with source_path.open("rb") as source, events.open("wb") as output, log.open("ab") as errors:
        return run_command(command, workdir, source, output, errors, seconds, env)


def run_command(command, workdir, source, output, errors, seconds, env):
    process = None
    cancellation = None
    waiting = False

    def interrupt(signum, _frame):
        # During launch and shutdown, record cancellation without interrupting cleanup.
        nonlocal cancellation
        cancellation = signum
        if waiting:
            raise SystemExit(128 + signum)

    previous = {signum: signal.signal(signum, interrupt) for signum in (signal.SIGINT, signal.SIGTERM)}
    try:
        process = subprocess.Popen(
            command, cwd=workdir, env=env, stdin=source, stdout=output, stderr=errors,
            start_new_session=True,
        )
        try:
            waiting = True
            if cancellation is None:
                return process.wait(timeout=seconds)
        finally:
            waiting = False
        raise SystemExit(128 + cancellation)
    except subprocess.TimeoutExpired:
        stop_group(process)
        if cancellation is not None:
            raise SystemExit(128 + cancellation)
        return 124
    except BaseException:
        if process is not None:
            stop_group(process)
        raise
    finally:
        for signum, handler in previous.items():
            signal.signal(signum, handler)
