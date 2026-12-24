import os
from pathlib import Path
import socket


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
    with Path(marker).open("ab") as out:
        out.write(b"!")
        out.flush()
        os.fsync(out.fileno())
    os._exit(71)


def descendant():
    import subprocess
    import sys
    return subprocess.Popen([sys.executable, "-I", "-c", "import threading; threading.Event().wait()"]).pid


def park(port):
    with socket.create_connection(("127.0.0.1", port), timeout=15) as peer:
        peer.sendall(b"!")
        return peer.recv(1) == b"+"


def encode_int(value):
    from google.protobuf.wrappers_pb2 import Int64Value
    return Int64Value(value=value).SerializeToString()


def numbers():
    return iter([7, 8])


def record(path, token):
    with Path(path).open("ab") as out:
        out.write(token.encode("utf-8"))
    return token


# Set only by the fixture's actual serving loop once connected.
serving_reader = None


def channel():
    if serving_reader is None:
        raise RuntimeError("missing serving reader")
    return serving_reader
