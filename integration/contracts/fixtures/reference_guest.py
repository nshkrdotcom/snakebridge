import os
from pathlib import Path
from snakebridge_guest import current_trace


def describe(value="omitted"):
    return "none" if value is None else value


def echo(value):
    return value


def identity():
    return os.getpid()


class Counter:
    def __init__(self, initial):
        self.value = initial

    def add(self, n):
        self.value += n
        return self.value


def crash(marker):
    # Append before exiting so a replay leaves an extra, observable record.
    with Path(marker).open("a", encoding="ascii") as out:
        out.write(current_trace()["trace_id"] + "\n")
        out.flush()
        os.fsync(out.fileno())
    os._exit(71)


def descendant():
    import subprocess
    import sys
    return subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(60)"]).pid
