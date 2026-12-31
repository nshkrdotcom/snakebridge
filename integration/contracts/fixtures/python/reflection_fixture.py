"""Small stateful foreign library used by independent native and ABI2 callers."""
_created_boxes = 0
_created_cursors = 0
_closed_cursors = 0


class Box:
    def __init__(self, values):
        global _created_boxes
        _created_boxes += 1
        self.values = list(values)

    def append(self, value):
        self.values.append(value)


class Cursor:
    def __init__(self, values):
        global _created_cursors
        _created_cursors += 1
        self.values, self.position, self.closed = list(values), 0, False

    def __iter__(self):
        return self

    def __next__(self):
        if self.closed or self.position == len(self.values):
            raise StopIteration
        value = self.values[self.position]
        self.position += 1
        return value

    def close(self):
        global _closed_cursors
        if self.closed:
            raise RuntimeError("foreign cursor finalized twice")
        self.closed = True
        _closed_cursors += 1
        return False  # Normal completion has the declared close meaning.


def echo(value="omitted", **kwargs):
    return [value, list(kwargs.items())]


def identity(value):
    return value


def fail():
    raise ValueError("native fixture failure")


def stats():
    return [_created_boxes, _created_cursors, _closed_cursors]


def _effect_exchange(port, kind, key, idempotent=False, hold=False):
    """Fixed external fixture protocol, independent of the SDK result channel.

    This is application behavior. The SDK does not provide durable execution
    or business-key deduplication. Only this fixture's private numeric listener
    can acknowledge the durable journal mutation.
    """
    import json
    import socket
    import struct

    if (type(port) is not int or not 1 <= port <= 65535 or kind not in ("effect", "finalizer")
            or type(key) is not str or not 1 <= len(key) <= 64 or not key.isascii()
            or type(idempotent) is not bool or type(hold) is not bool):
        raise ValueError("external fixture arguments")
    body = json.dumps(dict(kind=kind, key=key, idempotent=idempotent, hold=hold),
                      sort_keys=True, separators=(",", ":")).encode()
    with socket.create_connection(("127.0.0.1", port), timeout=10) as peer:
        peer.sendall(struct.pack(">I", len(body)) + body)

        def receive(size):
            chunks = bytearray()
            while len(chunks) < size:
                piece = peer.recv(size - len(chunks))
                if not piece:
                    raise EOFError("external fixture response")
                chunks.extend(piece)
            return bytes(chunks)

        size, = struct.unpack(">I", receive(4))
        if not 1 <= size <= 4096:
            raise ValueError("external fixture response bound")
        receipt = json.loads(receive(size))
        if (set(receipt) != {"kind", "key", "count", "request"} or receipt["kind"] != kind
                or receipt["key"] != key or type(receipt["count"]) is not int
                or type(receipt["request"]) is not int):
            raise ValueError("external fixture receipt")
        return receipt["count"]


def effect(port, key, idempotent=False, lose_result=False):
    count = _effect_exchange(port, "effect", key, idempotent)
    if lose_result:
        # The ledger has durably observed the effect. Actual native process
        # loss now prevents any terminal SDK frame or inferred completion.
        import os
        os._exit(67)
    return count


class AdverseCursor:
    def __init__(self, port, key, hold, fail):
        self.port, self.key, self.hold, self.fail = port, key, hold, fail
        self.closed = False

    def __iter__(self):
        return self

    def __next__(self):
        raise StopIteration

    def close(self):
        if self.closed:
            raise RuntimeError("original foreign finalizer repeated")
        self.closed = True
        _effect_exchange(self.port, "finalizer", self.key, hold=self.hold)
        if self.fail:
            raise RuntimeError("private foreign finalizer sentinel")
        return False
