"""A bounded independent fixture journal with causal, externally held replies.

The guest never owns this journal and no SDK result updates it. One controller
thread, a bounded observation queue and at most one accepted peer belong to
the original fixture. Stop/release and actual thread join are distinct facts.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import queue
import selectors
import socket
import struct
import threading


class EffectLedger:
    def __init__(self, path):
        self.path = Path(path)
        self.records = []
        self.counts = {}
        self.keys = set()
        self.events = queue.Queue(8)
        self.releases = []
        self.failure = None
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(4)
        self.port = self.listener.getsockname()[1]
        self.stop_read, self.stop_write = socket.socketpair()
        self.thread = threading.Thread(target=self._serve, name="original-effect-ledger")
        self.thread.start()

    @staticmethod
    def _receive(peer, size):
        chunks = bytearray()
        while len(chunks) < size:
            part = peer.recv(size - len(chunks))
            if not part:
                raise EOFError("fixture request truncated")
            chunks.extend(part)
        return bytes(chunks)

    def _serve(self):
        try:
            with self.path.open("xb", buffering=0) as journal, selectors.DefaultSelector() as selector:
                selector.register(self.listener, selectors.EVENT_READ, "peer")
                selector.register(self.stop_read, selectors.EVENT_READ, "stop")
                while True:
                    ready = selector.select()
                    if any(key.data == "stop" for key, _ in ready):
                        return
                    peer, _ = self.listener.accept()
                    with peer:
                        peer.settimeout(10)
                        self._request(peer, journal)
        except BaseException as error:
            self.failure = error

    def _request(self, peer, journal):
        size, = struct.unpack(">I", self._receive(peer, 4))
        if not 1 <= size <= 4096 or len(self.records) >= 64:
            raise ValueError("fixture journal capacity")
        request = json.loads(self._receive(peer, size))
        if (set(request) != {"kind", "key", "idempotent", "hold"}
                or request["kind"] not in ("effect", "finalizer")
                or type(request["key"]) is not str or not 1 <= len(request["key"]) <= 64
                or not request["key"].isascii() or type(request["idempotent"]) is not bool
                or type(request["hold"]) is not bool):
            raise ValueError("fixture journal request")
        identity = (request["kind"], request["key"])
        if not request["idempotent"] or identity not in self.keys:
            self.counts[identity] = self.counts.get(identity, 0) + 1
            self.keys.add(identity)
        record = dict(kind=request["kind"], key=request["key"], count=self.counts[identity],
                      request=len(self.records) + 1)
        body = json.dumps(record, sort_keys=True, separators=(",", ":")).encode()
        written = journal.write(body + b"\n")
        if written != len(body) + 1:
            raise OSError("fixture durable journal short write")
        os.fsync(journal.fileno())
        self.records.append(record)
        release = threading.Event()
        self.releases.append(release)
        self.events.put_nowait((dict(record), release))
        if request["hold"] and not release.wait(10):
            raise TimeoutError("original foreign finalizer barrier watchdog")
        peer.sendall(struct.pack(">I", len(body)) + body)

    def observed(self):
        record, release = self.events.get(timeout=10)
        durable = [json.loads(line) for line in self.path.read_text().splitlines()]
        if durable[record["request"] - 1] != record:
            raise AssertionError("mutation receipt preceded durable observation")
        return record, release

    def close(self):
        for release in self.releases:
            release.set()
        self.stop_write.sendall(b"X")
        self.thread.join(timeout=12)
        if self.thread.is_alive():
            raise AssertionError("original ledger thread remains unresolved")
        for peer in (self.listener, self.stop_read, self.stop_write):
            peer.close()
        if self.failure is not None:
            raise AssertionError("original ledger failed") from self.failure
