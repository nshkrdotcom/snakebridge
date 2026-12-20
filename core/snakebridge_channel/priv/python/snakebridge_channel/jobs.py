"""Local durable worker. Run under a service manager independent of the BEAM."""
import argparse
from contextlib import closing
import fcntl
import os
from pathlib import Path
import signal
import sqlite3
import stat
import time
from uuid import uuid4

from snakebridge_guest import Guest
from . import wire


def now_ms():
    return time.time_ns() // 1_000_000


def execute(guest, correlation, raw, remaining):
    ids = wire.decode_body(correlation.encode())
    operation = wire.decode_body(raw.encode())
    operation["payload"] = wire.decode_value(operation["payload"])
    if operation.get("ref") is not None:
        return "failed", '{"code":"durable_admission_deferred"}'
    if operation["namespace"] == "snakepit.resource":
        return "failed", '{"code":"scope_unsupported"}'
    request = dict(operation=operation, request_id=ids["request_id"], attempt_id=ids["attempt_id"],
                   trace=dict(trace_id=ids["trace_id"], span_id=ids["span_id"],
                              parent_span_id=ids["parent_span_id"], metadata={}), scope=None,
                   budget_ms=min(remaining, wire.MAX_BUDGET_MS))
    reply = guest.execute(request)
    if reply["error"] is not None:
        return "failed", wire.encode_body(reply["error"]).decode()
    return "completed", wire.encode_body(wire.encode_value(reply["value"])).decode()


def run_next(db, guest, release_id):
    # The transaction ends before Python starts. Host submission, cancellation
    # and reads can proceed while a callable is blocked.
    row = db.execute(
        "UPDATE jobs_v2 SET state='running', incarnation=? WHERE id=("
        "SELECT id FROM jobs_v2 WHERE state='queued' AND release_id=? AND deadline_ms>? ORDER BY rowid LIMIT 1"
        ") RETURNING id, operation, deadline_ms, budget_ms, correlation",
        (guest.incarnation_id, release_id, now_ms())).fetchall()
    if not row:
        return False

    job_id, operation, deadline, budget_ms, correlation = row[0]
    remaining = min(budget_ms, deadline - now_ms())
    if remaining <= 0:
        state, result = "failed", '{"code":"deadline_exceeded"}'
    else:
        # Default SIGALRM terminates even a blocked native call. The manager
        # contains descendants and restarts us. Recovery records uncertainty.
        signal.setitimer(signal.ITIMER_REAL, remaining / 1000)
        try:
            state, result = execute(guest, correlation, operation, remaining)
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)

    updated = db.execute(
        "UPDATE jobs_v2 SET state=?,outcome=?,terminal_ms=? "
        "WHERE id=? AND incarnation=? AND state IN ('running','cancel_requested')",
        (state, result, now_ms(), job_id, guest.incarnation_id))
    if updated.rowcount != 1:
        raise RuntimeError("lost job claim")
    return True


def serve(directory, release_id, *, guest_factory=Guest):
    if "\0" in release_id or not 1 <= len(release_id.encode("utf-8")) <= 256:
        raise ValueError("release ID must be 1 to 256 UTF-8 bytes without NUL")
    if not directory.is_absolute() or directory.is_symlink():
        raise ValueError("an absolute private store directory is required")
    fd = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        if stat.S_IMODE(os.fstat(fd).st_mode) & 0o077:
            raise ValueError("private store directory required")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        uri = (directory / "jobs.sqlite3").as_uri() + "?mode=rw"
        with closing(sqlite3.connect(uri, uri=True, isolation_level=None)) as db:
            db.execute("PRAGMA synchronous=FULL")
            if (db.execute("PRAGMA application_id").fetchone() != (0x534A4F42,) or
                    db.execute("PRAGMA user_version").fetchone() != (4,)):
                raise ValueError("unsupported job store")
            guest = guest_factory("jobs", uuid4().hex)
            db.execute("UPDATE jobs_v2 SET state='unknown',terminal_ms=? "
                       "WHERE state IN ('running','cancel_requested')", (now_ms(),))
            while True:
                if db.execute("SELECT 1 FROM jobs_v2 WHERE state='queued' LIMIT 1").fetchone() is None:
                    time.sleep(0.1)
                    continue
                now = now_ms()
                db.execute("UPDATE jobs_v2 SET state='expired',terminal_ms=? "
                           "WHERE state='queued' AND deadline_ms<=?", (now, now))
                if not run_next(db, guest, release_id):
                    time.sleep(0.1)
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--release-id", required=True, help="workload release from the deployment manifest")
    args = parser.parse_args()
    signal.signal(signal.SIGALRM, signal.SIG_DFL)
    serve(args.directory, args.release_id)


if __name__ == "__main__":
    main()
