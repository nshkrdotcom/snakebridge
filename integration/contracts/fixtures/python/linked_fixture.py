import os
import socket


def barrier(port):
    with socket.create_connection(("127.0.0.1", port), timeout=15) as peer:
        peer.sendall(b"!")
        command = peer.recv(1)
        if command == b"x":
            os._exit(71)
        return os.getpid()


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
