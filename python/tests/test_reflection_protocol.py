"""Actual PG3/SDK/ABI2 histories over inherited pipes in fresh native processes.

The semantic oracle is a separate interpreter importing only the foreign fixture.
These source tests deliberately make no claim about BEAM, TLS, packages or Sub
custody. Each driver exit also attempts a forbidden second serve in the same PID.
"""
import asyncio
from dataclasses import replace
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

from snakebridge_guest.values import Bytes, Extension, Handle, from_wire, to_wire
from snakepit_guest import decode, encode
from snakepit_guest.context import LIMITS

ROOT = Path(__file__).resolve().parents[2]
PRINCIPAL = dict(kind="local_host", subject="reflection-controller", tenant=None, delegation_id=None)
CHILD = r'''
import json, os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from snakepit_guest import serve
from snakepit_guest.context import GuestDescriptor, LIMITS
from snakepit_guest.transport import TransportConfig
from snakebridge_guest.reflection import Handler
descriptor = GuestDescriptor("a"*64, "b"*64, 3, 4, ("trusted_dynamic",),
    dict(copied=True, serial=True, scoped_buffer=True), LIMITS, 30000, "reflection-fixture")
transport = TransportConfig(kind="managed", readiness_ms=3000, cleanup_ms=1000,
    principal_policies={"reflection-fixture": dict(kind="local_host", subject="reflection-controller", tenant=None, delegation_id=None)})
handlers = []
def factory(context):
    handler = Handler(context)
    handlers.append(handler)
    return handler
first = serve(descriptor, factory, transport=transport)
second = serve(descriptor, factory, transport=transport)
facts = dict(original_os_pid=os.getpid(), first=dict(reason=first.reason, cleanup=first.cleanup.to_wire()),
    second=dict(reason=second.reason, cleanup=second.cleanup.to_wire()), factories=len(handlers),
    cached_cleanup=first.cleanup is second.cleanup)
if handlers:
    guest = handlers[0].guest
    facts.update(live_handles=guest.resource_count, cached_finalizer=guest.close_all() is first.cleanup)
if "reflection_fixture" in sys.modules:
    foreign = sys.modules["reflection_fixture"]
    facts.update(native_stats=foreign.stats(), broken_close_attempts=foreign.broken_stats())
Path(sys.argv[2]).write_text(json.dumps(facts, sort_keys=True))
'''


def packet(method, body, sequence=0):
    return dict(protocol=4, kind="request", method=method, delivery_seq=str(sequence),
                call_id=f"{sequence + 1:032x}", body=body)


def normalize(value):
    if type(value) is Handle:
        return {"handle_kind": value.kind}
    if type(value) is Bytes:
        return {"bytes_hex": value.data.hex()}
    if type(value) is Extension:
        child = normalize(value.value)
        if value.name in ("set", "frozenset"):
            child.sort(key=lambda item: json.dumps(item, sort_keys=True, separators=(",", ":")))
        return {"extension": value.name, "value": child}
    if type(value) is int:
        return {"integer": str(value)}
    if type(value) is list:
        return list(map(normalize, value))
    if type(value) is dict:
        return {key: normalize(child) for key, child in value.items()}
    return value


class Peer:
    def __init__(self, test, root):
        self.test, self.root, self.sequence, self.scope = test, root, 0, None

    async def start(self, *, grant_ms=10000, principal=None):
        import snakebridge_guest
        import snakepit_guest
        site = self.root / "site"
        site.mkdir()
        for module in (snakebridge_guest, snakepit_guest):
            shutil.copytree(Path(module.__file__).resolve().parent, site / module.__name__,
                            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        shutil.copy2(ROOT / "integration/contracts/fixtures/python/reflection_fixture.py", site)
        self.receipt = self.root / "termination.json"
        self.child = await asyncio.create_subprocess_exec(sys.executable, "-I", "-B", "-c", CHILD,
            str(site), str(self.receipt), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE, limit=65536)
        self.errors = asyncio.create_task(self.drain(self.child.stderr))
        hello = packet("hello", dict(client_id="1"*32, worker_id="reflection-worker",
            authority_id="reflection-authority", authority_epoch="2"*32, access_profile="trusted_dynamic",
            session_principal=dict(PRINCIPAL if principal is None else principal), release_id="a"*64,
            deployment_sha256="b"*64, codec_version=3, required_capabilities=["copied", "scoped_buffer", "serial"],
            limits=dict(LIMITS), custody_ref=None, launch_proof=None,
            session_grant=dict(mode="fixed", grant_ms=grant_ms, ttl_ms=None, hard_ms=30000,
                               cleanup_reserve_ms=20)))
        await self.send(hello)
        if principal is None:
            ready = await self.reply(hello)
            self.test.assertEqual(ready["status"], "ok")
            self.fence = ready["body"]["fence"]
        return self

    async def drain(self, stream):
        output = bytearray()
        while data := await stream.read(4096):
            output.extend(data)
            self.test.assertLessEqual(len(output), 65536, "bounded diagnostic output")
        return bytes(output)

    async def send(self, request):
        self.child.stdin.write(encode(request))
        await asyncio.wait_for(self.child.stdin.drain(), 5)

    async def reply(self, request):
        head = await asyncio.wait_for(self.child.stdout.readexactly(4), 5)
        count = int.from_bytes(head, "big")
        self.test.assertLessEqual(count, 262144)
        data = await asyncio.wait_for(self.child.stdout.readexactly(count), 5)
        value = decode(head + data, request=request)
        if hasattr(self, "fence"):
            self.test.assertEqual(value["body"]["fence"], self.fence, "same original SDK session")
        return value

    async def invoke(self, name, payload, *, namespace="snakebridge.python/2"):
        self.sequence += 1
        operation = dict(namespace=namespace, name=name, ref=None, payload=to_wire(payload))
        request = dict(request_id=f"request-{self.sequence}", attempt_id=f"attempt-{self.sequence}",
            budget_ms=100, scope=self.scope, trace=dict(trace_id="7"*32, span_id="8"*16,
                parent_span_id=None, trace_flags="00", tracestate=None, metadata=dict(type="map", value=[])),
            operation=operation)
        message = packet("invoke", dict(fence=self.fence, request=request), self.sequence)
        await self.send(message)
        reply = await self.reply(message)
        if reply["status"] == "error":
            return dict(status="rejected", error=reply["body"]["error"]["code"], value=None)
        outcome = reply["body"]["outcome"]
        return dict(status=outcome["status"], error=outcome["error"]["code"] if outcome["error"] else None,
                    value=from_wire(outcome["value"]))

    async def call(self, name, path=None, args=(), pairs=(), receiver=None, policy="copy"):
        payload = dict(args=list(args), kwargs=Extension("python", "dict", list(pairs)), result_policy=dict(mode=policy))
        if receiver is None:
            payload.update(module="reflection_fixture", path=path)
        else:
            payload["receiver"] = receiver
            if path is not None:
                payload["path"] = path
        return await self.invoke(name, payload)

    async def open_scope(self):
        scope = {key: self.fence[key] for key in ("authority_id", "authority_epoch", "domain_epoch")}
        scope.update(domain_id=self.fence["worker_id"], id="3"*32, owner_id="reflection-owner", generation=0, pool=None)
        observed = await self.invoke("open_scope", scope, namespace="snakepit.resource")
        self.test.assertEqual(observed, dict(status="completed", error=None, value=scope))
        self.scope = scope

    async def finish(self, *, close=True):
        if close:
            self.sequence += 1
            request = packet("close", dict(fence=self.fence), self.sequence)
            await self.send(request)
            closed = await self.reply(request)
            self.test.assertEqual(closed["status"], "ok")
        if not self.child.stdin.is_closing():
            self.child.stdin.close()
        await asyncio.wait_for(self.child.wait(), 5)
        self.test.assertEqual(self.child.returncode, 0, (await self.errors).decode())
        self.test.assertEqual(await asyncio.wait_for(self.child.stdout.read(65536), 5), b"")
        facts = json.loads(self.receipt.read_text())
        self.test.assertEqual(facts["original_os_pid"], self.child.pid)
        self.test.assertEqual(facts["second"]["reason"], "initialization_failed")
        self.test.assertTrue(facts["cached_cleanup"])
        self.test.assertLessEqual(facts["factories"], 1)
        if facts["factories"]:
            self.test.assertTrue(facts["cached_finalizer"])
        return facts

    async def dispose(self):
        if not hasattr(self, "child"):
            return
        if self.child.returncode is None:
            self.child.kill()
            await asyncio.wait_for(self.child.wait(), 5)
        await asyncio.wait_for(self.errors, 5)


class ReflectionProtocol(unittest.TestCase):
    def test_actual_rich_ordered_resource_history_matches_independent_native_oracle(self):
        asyncio.run(self.history())

    async def history(self):
        actions = [dict(kind="box", values=[1]), dict(kind="cursor", values=[2])]
        actions += [dict(kind="rich", name=name) for name in ("bigint", "bytes", "tuple", "dict", "set", "frozenset", "nan")]
        actions += [dict(kind="kwargs", omit=True, value=None, pairs=[["z", 2], ["a", 1]]),
            dict(kind="kwargs", omit=False, value=None, pairs=[["a", 1], ["z", 2]]), dict(kind="error"),
            dict(kind="append", index=0, value=3), dict(kind="attr", index=0), dict(kind="stale", index=0),
            dict(kind="next", index=0), dict(kind="next", index=0), dict(kind="next", index=0)]
        with tempfile.TemporaryDirectory(prefix="bridge-reflection-protocol-") as directory:
            root = Path(directory).resolve()
            document, output = root / "native-input.json", root / "native-output.json"
            document.write_text(json.dumps(dict(schema="snakebridge.reflection.history/1", actions=actions)))
            oracle = await asyncio.create_subprocess_exec(sys.executable, "-I", "-B",
                str(ROOT / "integration/contracts/fixtures/foundation/native_reflection.py"),
                "--library", str(ROOT / "integration/contracts/fixtures/python/reflection_fixture.py"),
                "--input", str(document), "--output", str(output), stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE, limit=65536)
            try:
                out, err = await asyncio.wait_for(oracle.communicate(), 5)
                self.assertEqual((oracle.returncode, out, err), (0, b"", b""))
            finally:
                if oracle.returncode is None:
                    oracle.kill()
                    await asyncio.wait_for(oracle.wait(), 5)
            expected = json.loads(output.read_text())
            peer = Peer(self, root)
            try:
                await peer.start()
                await peer.open_scope()
                values = dict(bigint=10**90+7, bytes=Bytes(b"\0\xff"), tuple=Extension("python", "tuple", [3, None]),
                    dict=Extension("python", "dict", [["z", 1], [7, "integer-key"]]),
                    set=Extension("python", "set", [2, 1]), frozenset=Extension("python", "frozenset", [2, 1]),
                    nan=Extension("python", "float", "nan"))
                observed, box, cursor = [], None, None
                for action in actions:
                    kind = action["kind"]
                    if kind in ("box", "cursor"):
                        result = await peer.call("construct", ["Box" if kind == "box" else "Cursor"], [action["values"]], policy="ref")
                        if kind == "box":
                            box = result["value"]
                        else:
                            cursor = result["value"]
                    elif kind == "rich":
                        result = await peer.call("call", ["identity"], [values[action["name"]]])
                    elif kind == "kwargs":
                        result = await peer.call("call", ["echo"], [] if action["omit"] else [action["value"]], action["pairs"])
                    elif kind == "error":
                        result = await peer.call("call", ["fail"])
                    elif kind == "append":
                        result = await peer.call("method", ["append"], [action["value"]], receiver=box)
                    elif kind in ("attr", "stale"):
                        result = await peer.call("attr", ["values"], receiver=box if kind == "attr" else replace(box, domain_epoch="9"*32))
                    else:
                        result = await peer.call("next", receiver=cursor)
                    observed.append(dict(result, value=normalize(result["value"])))
                self.assertEqual(observed, expected["observations"])
                before = await peer.call("call", ["stats"])
                self.assertEqual(before["value"], expected["native_stats_before"])
                result = await peer.invoke("close_scope", None, namespace="snakepit.resource")
                self.assertEqual(result, dict(status="completed", error=None, value=None))
                peer.scope = None
                after = await peer.call("call", ["stats"])
                self.assertEqual(after["value"], expected["native_stats_after"])
                facts = await peer.finish()
                self.assertEqual(facts["first"], dict(reason="closed", cleanup=dict(state="complete")))
                self.assertEqual(facts["live_handles"], 0)
            finally:
                await peer.dispose()

    def test_actual_foreign_finalizer_debt_survives_close_and_second_serve(self):
        asyncio.run(self.terminal("finalizer"))

    def test_actual_transport_loss_closes_original_resources_and_consumes_serve(self):
        asyncio.run(self.terminal("transport_lost"))

    def test_actual_grant_expiry_closes_original_resources_and_consumes_serve(self):
        asyncio.run(self.terminal("grant_expired"))

    def test_actual_protocol_failure_closes_original_resources_and_consumes_serve(self):
        asyncio.run(self.terminal("protocol_failed"))

    def test_actual_failed_hello_never_constructs_handler_but_consumes_serve(self):
        asyncio.run(self.terminal("initialization_failed"))

    async def terminal(self, kind):
        with tempfile.TemporaryDirectory(prefix="bridge-reflection-terminal-") as directory:
            root = Path(directory).resolve()
            peer = Peer(self, root)
            try:
                await peer.start(grant_ms=1000 if kind == "grant_expired" else 10000,
                    principal=dict(PRINCIPAL, subject="wrong-controller") if kind == "initialization_failed" else None)
                if kind == "initialization_failed":
                    facts = await peer.finish(close=False)
                    self.assertEqual(facts["factories"], 0)
                else:
                    await peer.open_scope()
                    result = await peer.call("construct", ["BrokenCursor" if kind == "finalizer" else "Cursor"], [[1]], policy="ref")
                    self.assertEqual(result["status"], "completed")
                    self.assertIsNone(result["error"])
                    if kind == "protocol_failed":
                        peer.child.stdin.write(b"\0\0\0\x05PG3\0\xff")
                        await asyncio.wait_for(peer.child.stdin.drain(), 5)
                    if kind == "grant_expired":
                        # The real original grant expires while no EOF/close is
                        # supplied. Waiting for process exit is observation, not
                        # a timeout used as retirement evidence.
                        await asyncio.wait_for(peer.child.wait(), 5)
                    facts = await peer.finish(close=kind == "finalizer")
                    self.assertEqual(facts["factories"], 1)
                self.assertEqual(facts["first"]["reason"], "closed" if kind == "finalizer" else kind)
                if kind == "finalizer":
                    self.assertEqual(facts["first"]["cleanup"], dict(state="unresolved", reason_code="finalizer_failed"))
                    self.assertEqual((facts["live_handles"], facts["broken_close_attempts"]), (1, 1))
                else:
                    self.assertEqual(facts["first"]["cleanup"], dict(state="complete"))
                    if kind != "initialization_failed":
                        self.assertEqual((facts["live_handles"], facts["native_stats"]), (0, [0, 1, 1]))
            finally:
                await peer.dispose()


if __name__ == "__main__":
    unittest.main()
