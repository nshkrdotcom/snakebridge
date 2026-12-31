"""Real SDK PG3 pipes exercise the pinned installed application factory boundary.

Each case installs the exact imported SDK source into a private site directory,
then starts a fresh isolated Python process through the production launch entry.
This is an actual pipe/Hello/application test, not a wheel, BEAM or TLS claim.
"""
import asyncio
import hashlib
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

from snakebridge_guest.values import Extension, from_wire, to_wire
from snakepit_guest import decode, encode
from snakepit_guest.context import LIMITS

PRINCIPAL = dict(kind="local_host", subject="application-controller", tenant=None, delegation_id=None)
CHILD = r'''
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from snakebridge_guest.launch import run
first = run(sys.argv[2], sys.argv[3], sys.argv[4])
loaded = "snakebridge_application" in sys.modules
second = run(sys.argv[2], sys.argv[3], sys.argv[4])
Path(sys.argv[5]).write_text(json.dumps({"first":first,"second":second,"loaded":loaded}))
'''
APPLICATION = '''from pathlib import Path
marker = Path(__file__).parent.parent / "application-events"
with marker.open("a") as out: out.write("import\\n")
class Adapter:
    def namespaces(self): return ("app.authentication/1",)
    def prepare(self, name, payload):
        with marker.open("a") as out: out.write("prepare\\n")
        if name != "echo": raise ValueError("unsupported fixture operation")
        return payload
    def invoke(self, value):
        with marker.open("a") as out: out.write("invoke\\n")
        return value

def create_adapters(context):
    with marker.open("a") as out: out.write("factory\\n")
    if context.access_profile != "constrained_service": raise ValueError("profile")
    return (Adapter(),)
'''


def packet(method, body, sequence=0):
    return dict(protocol=4, kind="request", method=method, delivery_seq=str(sequence),
                call_id=f"{sequence + 1:032x}", body=body)


class InstalledApplicationProtocol(unittest.TestCase):
    def test_actual_hello_missing_or_wrong_principal_never_imports_installed_application(self):
        for mode in ("missing", "wrong"):
            with self.subTest(mode=mode):
                asyncio.run(self.history(mode))

    def test_actual_installed_application_reuses_one_session_then_rejects_second_serve(self):
        asyncio.run(self.history("valid"))

    async def history(self, mode):
        import snakebridge_guest
        import snakepit_guest
        with tempfile.TemporaryDirectory(prefix="bridge-application-protocol-") as directory:
            root = Path(directory).resolve()
            site = root / "site"
            site.mkdir()
            for module in (snakebridge_guest, snakepit_guest):
                shutil.copytree(Path(module.__file__).resolve().parent, site / module.__name__,
                                ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
            (site / "snakebridge_application.py").write_text(APPLICATION)
            limits = dict(LIMITS, live_handles=0, scopes=0, payload_handles=0)
            files = {str(path.relative_to(site)).replace("\\", "/"): hashlib.sha256(path.read_bytes()).hexdigest()
                     for path in site.rglob("*") if path.is_file()}
            manifest = dict(schema=3, language="python", target="fixture-native-python",
                contracts=dict(guest_message=4, value_encoding="pg3/1", handler_abi="snakepit.handler/2",
                               binding_abi="snakebridge.python/2"),
                provenance=dict(plan_id="a"*64, plan_schema="snakebridge.surface/3", compiler_id="snakebridge.compiler/5",
                                pit_guest_sdk_version="2.0.0", bridge_guest_sdk_version="2.0.0"),
                handler=dict(allowed_access_profiles=["constrained_service"],
                    capabilities=dict(copied=True, serial=True, scoped_buffer=False), supported_limits=limits,
                    configured_hard_ms=30000, session_principal_policy_ref="application-fixture"),
                files={}, executable_sha256=hashlib.sha256(Path(sys.executable).read_bytes()).hexdigest(),
                environment=dict(site="site", files=files))
            raw = json.dumps(manifest, sort_keys=True, separators=(",", ":")).encode()
            pin = hashlib.sha256(raw).hexdigest()
            manifest_path = root / "manifest.json"
            manifest_path.write_bytes(raw)
            transport = root / "transport.json"
            transport.write_text(json.dumps(dict(kind="managed", readiness_ms=3000, cleanup_ms=1000,
                principal_policies={"application-fixture": PRINCIPAL})))
            receipt = root / "termination.json"
            child = await asyncio.create_subprocess_exec(sys.executable, "-I", "-B", "-c", CHILD, str(site),
                str(manifest_path), pin, str(transport), str(receipt), stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, limit=65536)
            async def stderr():
                output = bytearray()
                while data := await child.stderr.read(4096):
                    output.extend(data)
                    self.assertLessEqual(len(output), 65536, "bounded diagnostic output")
                return bytes(output)
            errors = asyncio.create_task(stderr())
            async def reply(request):
                head = await asyncio.wait_for(child.stdout.readexactly(4), 5)
                count = int.from_bytes(head, "big")
                self.assertLessEqual(count, 32768)
                body = await asyncio.wait_for(child.stdout.readexactly(count), 5)
                return decode(head + body, request=request)
            async def send(request, generic=False):
                child.stdin.write(encode(request, _generic=generic))
                await asyncio.wait_for(child.stdin.drain(), 5)
            try:
                release = hashlib.sha256(b"snakebridge.runtime-release/1\0" + b"a"*64).hexdigest()
                hello = packet("hello", dict(client_id="1"*32, worker_id="installed-application",
                    authority_id="application", authority_epoch="2"*32, access_profile="constrained_service",
                    session_principal=dict(PRINCIPAL), release_id=release, deployment_sha256=pin,
                    codec_version=3, required_capabilities=["copied", "serial"], limits=limits,
                    custody_ref=None, launch_proof=None,
                    session_grant=dict(mode="fixed", grant_ms=10000, ttl_ms=None, hard_ms=30000,
                                       cleanup_reserve_ms=500)))
                if mode == "missing":
                    del hello["body"]["session_principal"]
                elif mode == "wrong":
                    hello["body"]["session_principal"]["subject"] = "unapproved-controller"
                await send(hello, generic=mode == "missing")
                if mode == "valid":
                    ready = await reply(hello)
                    self.assertEqual(ready["status"], "ok")
                    fence = ready["body"]["fence"]
                    self.assertEqual((root / "application-events").read_text().splitlines(), ["import", "factory"])
                    for sequence in (1, 2):
                        value = dict(sequence=sequence, copied=[3, 1, 2])
                        operation = dict(namespace="app.authentication/1", name="echo", ref=None, payload=to_wire(value))
                        request = dict(request_id=f"request-{sequence}", attempt_id=f"attempt-{sequence}", budget_ms=1000,
                            scope=None, trace=dict(trace_id="7"*32, span_id="8"*16, parent_span_id=None,
                                trace_flags="00", tracestate=None, metadata=dict(type="map", value=[])), operation=operation)
                        invocation = packet("invoke", dict(fence=fence, request=request), sequence)
                        await send(invocation)
                        result = await reply(invocation)
                        outcome = result["body"]["outcome"]
                        self.assertEqual(outcome["status"], "completed")
                        self.assertIsNone(outcome["error"])
                        # Neutral maps are canonical unordered input. ABI2
                        # returns Python dictionaries as explicit ordered pairs.
                        self.assertEqual(from_wire(outcome["value"]),
                            Extension("python", "dict", [[key, value[key]] for key in sorted(value)]))
                    closing = packet("close", dict(fence=fence), 3)
                    await send(closing)
                    closed = await reply(closing)
                    self.assertEqual(closed["body"]["cleanup"], {"state": "complete"})
                child.stdin.close()
                await asyncio.wait_for(child.wait(), 5)
                self.assertEqual(child.returncode, 0, (await errors).decode())
                self.assertEqual(await asyncio.wait_for(child.stdout.read(65536), 5), b"")
                observed = json.loads(receipt.read_text())
                self.assertEqual(observed, dict(first=0 if mode == "valid" else 1, second=1, loaded=mode == "valid"))
                if mode == "valid":
                    self.assertEqual((root / "application-events").read_text().splitlines(),
                                     ["import", "factory", "prepare", "invoke", "prepare", "invoke"])
                else:
                    self.assertFalse((root / "application-events").exists(), "failed Hello executed installed application")
            finally:
                if child.returncode is None:
                    child.kill()
                    await asyncio.wait_for(child.wait(), 5)
                await asyncio.wait_for(errors, 5)


if __name__ == "__main__":
    unittest.main()
