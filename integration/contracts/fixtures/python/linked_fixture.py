import os
from threading import Event


def barrier(marker):
    if marker:
        with open(marker, "ab") as out:
            out.write(b"!")
            out.flush()
            os.fsync(out.fileno())
    os.write(2, b"!")
    # A blocked foreign operation with a finite leak guard, not a test delay.
    Event().wait(15)
    raise TimeoutError("barrier was not terminated")


def pressure(n):
    if not 0 <= n <= 2097152:
        raise ValueError
    while n:
        n -= os.write(2, b"." * min(n, 8192))
    return os.getpid()


def nonfinite(_value):
    return float("inf")


def wrong_type(_value):
    return "not an integer"


def invalid_retained(_value):
    return None
