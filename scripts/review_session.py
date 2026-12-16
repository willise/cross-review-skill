"""Bind reviewer history to one parent conversation without using a global latest session."""

from contextlib import contextmanager, suppress
import fcntl
import hashlib
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile
from uuid import UUID

from review_process import REVIEW_MODEL


def read_events(events):
    with events.open(encoding="utf-8", errors="replace") as source:
        for line in source:
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue  # Timeout can interrupt a JSON line.
            if isinstance(event, dict):
                yield event


def add_session_options(parser):
    parser.add_argument("--host-session-id", default="")
    parser.add_argument("--fresh-session", type=int, choices=(0, 1), default=0)


class ReviewSession:
    def __init__(self, output, directory=None):
        self.output = output
        self.directory = directory
        self.previous = None
        if directory:
            self.path = directory / "session-id"
            if self.path.exists():
                self.previous = str(UUID(self.path.read_text().strip()))

    def record(self, **fields):
        with (self.output / "run-summary.txt").open("a") as summary:
            for key, value in fields.items():
                summary.write(f"{key}={value}\n")

    def save(self, session_id):
        if not self.directory:
            return
        if not isinstance(session_id, str) or str(UUID(session_id)) != session_id:
            raise ValueError("Missing or invalid session ID.")
        if self.previous == session_id:
            return
        if self.previous:
            raise ValueError("Reviewer returned a different session ID.")
        tmp = NamedTemporaryFile(mode="w", dir=self.directory, delete=False)
        try:
            with tmp:
                tmp.write(session_id + "\n")
            os.replace(tmp.name, self.path)
        except OSError:
            with suppress(FileNotFoundError):
                Path(tmp.name).unlink()
            raise
        self.previous = session_id


@contextmanager
def reviewer_session(args, reviewer):
    if not args.host_session_id:
        session = ReviewSession(args.output_dir)
        session.record(session_mode="isolated")
        yield session
        return

    scope = [args.host_session_id, str(args.repo.resolve()), reviewer, REVIEW_MODEL]
    key = hashlib.sha256(json.dumps(scope).encode()).hexdigest()
    root = Path(os.environ.get("XDG_STATE_HOME") or "")
    if not root.is_absolute():
        root = Path.home() / ".local/state"
    directory = root / "cross-code-review" / "sessions" / key
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Keep the lock through both CLI calls, including Claude's timeout wrap-up.
    with (directory / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.fresh_session:
            with suppress(FileNotFoundError):
                (directory / "session-id").unlink()
        try:
            session = ReviewSession(args.output_dir, directory)
        except ValueError:
            with (args.output_dir / "assessor-run.log").open("a") as log:
                log.write("Invalid saved reviewer ID. Use --fresh-session to reset.\n")
            raise SystemExit(1)
        session.record(session_mode="resumed" if session.previous else "new", session_file=session.path)
        yield session
