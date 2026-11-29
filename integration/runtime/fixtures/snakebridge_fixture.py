"""Real Python workload used only by the public-call integration fixture."""
import json
from pathlib import Path
import time

from snakebridge_guest import current_trace


def echo(value=None, **kwargs):
    return {"value": value, "kwargs": kwargs}


class Counter:
    def __init__(self, value=0):
        self.value = value

    def add(self, amount):
        self.value += amount
        return self.value


def block_after_dispatch(marker, release, completed):
    Path(marker).write_text(json.dumps(current_trace(), sort_keys=True))
    deadline = time.monotonic() + 20
    while not Path(release).exists():
        if time.monotonic() > deadline:
            raise TimeoutError("fixture release barrier was not opened")
        time.sleep(0.01)
    Path(completed).write_text("guest continued after connection loss")
    return 17
