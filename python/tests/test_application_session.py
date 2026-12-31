"""Installed constrained assembly across the real SDK2 authenticated boundary.

Each case copies the actual SDK sources into a private, non-editable site and
starts a fresh interpreter. The controller owns its TLS socket; the fixture
owns the child process. Neither an EOF nor TLS liveness is a cleanup receipt.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest

from snakepit_guest import decode, encode
from snakepit_guest.context import LIMITS
from snakepit_guest.transport import TLSCredentials, TransportConfig, _context, _tls, read_exact, write_all
from snakebridge_guest.values import Bytes, Extension, Handle, from_wire, to_wire


PRINCIPAL = dict(kind="authenticated", subject="controller", tenant=None, delegation_id=None)


def native_target():
    """Pin this fixture's real interpreter machine; do not label emulation native."""
    if sys.platform == "linux":
        with open("/proc/self/exe", "rb") as executable:
            header = executable.read(64)
        if header[:6] != b"\x7fELF\x02\x01":
            raise RuntimeError("unsupported interpreter ELF class/endianness")
        machine, = struct.unpack_from("<H", header, 18)
        kernel = os.uname()
        if "microsoft" in kernel.release.lower():
            raise RuntimeError("native Linux fixture requires a non-WSL kernel")
        return {(62, "x86_64"): "x86_64-unknown-linux-gnu",
                (183, "aarch64"): "aarch64-unknown-linux-gnu"}[(machine, kernel.machine)]
    if sys.platform == "win32":
        import ctypes
        from ctypes import wintypes
        library = ctypes.WinDLL("kernel32", use_last_error=True)
        library.GetCurrentProcess.restype = wintypes.HANDLE
        library.IsWow64Process2.argtypes = (wintypes.HANDLE, ctypes.POINTER(wintypes.USHORT),
                                            ctypes.POINTER(wintypes.USHORT))
        library.IsWow64Process2.restype = wintypes.BOOL
        process, native = wintypes.USHORT(), wintypes.USHORT()
        if not library.IsWow64Process2(library.GetCurrentProcess(), ctypes.byref(process), ctypes.byref(native)):
            raise ctypes.WinError(ctypes.get_last_error())
        if process.value != 0:
            raise RuntimeError("emulated interpreter cannot qualify a native Windows fixture")
        return {0x8664: "x86_64-pc-windows-msvc", 0xAA64: "aarch64-pc-windows-msvc"}[native.value]
    raise RuntimeError("unsupported native fixture host")


class InstalledAuthenticatedApplication(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="bridge-authenticated-application-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name).resolve()
        self.openssl = os.environ.get("SNAKEPIT_TEST_OPENSSL") or shutil.which("openssl")
        self.assertIsNotNone(self.openssl, "actual authentication fixture requires OpenSSL")
        self.command("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                     "-subj", "/CN=private-bridge-fixture", "-keyout", "ca.key", "-out", "ca.pem")
        for serial, name in enumerate(("service", "controller"), 1):
            (self.root / (name + ".ext")).write_text(
                "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\n"
                "extendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=DNS:" + name + ".invalid\n")
            self.command("req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=" + name + ".invalid",
                         "-keyout", name + ".key", "-out", name + ".csr")
            self.command("x509", "-req", "-in", name + ".csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                         "-set_serial", str(serial), "-days", "1", "-extfile", name + ".ext", "-out", name + ".pem")

    def command(self, *arguments):
        result = subprocess.run([self.openssl, *arguments], cwd=self.root, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, "private certificate preparation failed")
        self.assertLess(len(result.stdout) + len(result.stderr), 65_536)

    def installed(self, name, port, mode, profile="constrained_service"):
        import snakebridge_guest
        import snakepit_guest
        root = self.root / name
        site = root / "site-packages"
        site.mkdir(parents=True)
        for module in (snakebridge_guest, snakepit_guest):
            source = Path(module.__file__).resolve().parent
            destination = site / source.name
            destination.mkdir()
            for path in source.glob("*.py"):
                shutil.copy2(path, destination / path.name)
        body = '''from pathlib import Path
marker = Path(__file__).with_name("effects")
def effect(value):
    with marker.open("a") as stream:
        stream.write(value + "\\n")
        stream.flush()
effect("import")
class Adapter:
    def namespaces(self): return ("app.authenticated/1",)
    def prepare(self, name, payload):
        if name != "sum" or type(payload) is not list or not all(type(x) is int for x in payload):
            raise ValueError("fixture arguments")
        return tuple(payload)
    def invoke(self, values):
        effect("invoke")
        return sum(values)
def create_adapters(context):
    if context.access_profile != "constrained_service": raise ValueError("profile")
    effect("factory")
    return (Adapter(),)
'''
        (site / "snakebridge_application.py").write_text(body)
        fixture = Path(__file__).resolve().parents[2] / "integration/contracts/fixtures/python/reflection_fixture.py"
        shutil.copy2(fixture, site / fixture.name)
        inventory = {p.relative_to(site).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                     for p in sorted(site.rglob("*.py"))}
        resources = profile == "trusted_dynamic"
        limits = dict(LIMITS) if resources else dict(LIMITS, live_handles=0, scopes=0, payload_handles=0)
        policy = dict(allowed_access_profiles=[profile],
                      capabilities=dict(copied=True, serial=True, scoped_buffer=resources),
                      supported_limits=limits, configured_hard_ms=30_000,
                      session_principal_policy_ref="approved-controller")
        plan = hashlib.sha256(json.dumps(policy, sort_keys=True).encode()).hexdigest()
        manifest = dict(schema=3, language="python", target=native_target(),
                        contracts=dict(guest_message=4, value_encoding="pg3/1", handler_abi="snakepit.handler/2",
                                       binding_abi="snakebridge.python/2"),
                        provenance=dict(plan_id=plan, plan_schema="snakebridge.surface/3",
                                        compiler_id="snakebridge.compiler/5", pit_guest_sdk_version="2.0.0",
                                        bridge_guest_sdk_version="2.0.0"), handler=policy, files={},
                        executable_sha256=hashlib.sha256(Path(sys.executable).read_bytes()).hexdigest(),
                        environment=dict(site="site-packages", files=inventory))
        manifest_bytes = json.dumps(manifest, sort_keys=True).encode()
        (root / "manifest.json").write_bytes(manifest_bytes)
        pin = hashlib.sha256(manifest_bytes).hexdigest()
        config = dict(kind="tls", role="dial", endpoint_host="127.0.0.1", port=port,
                      peer_name="not-approved.invalid" if mode == "wrong_tls_peer" else "controller.invalid",
                      credentials=dict(certificate=str(self.root / "service.pem"),
                                       private_key=str(self.root / "service.key"), trust_roots=str(self.root / "ca.pem")),
                      readiness_ms=5000, connect_timeout_ms=5000, handshake_timeout_ms=5000, cleanup_ms=1000,
                      principal_policies={"approved-controller": PRINCIPAL})
        (root / "transport.json").write_text(json.dumps(config))
        program = '''import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from snakebridge_guest.launch import run
first = run(*sys.argv[2:5])
second = run(*sys.argv[2:5])
Path(sys.argv[5]).write_text(json.dumps({"first": first, "second": second}))
raise SystemExit(0)
'''
        child = subprocess.Popen([sys.executable, "-I", "-B", "-c", program, str(site), str(root / "manifest.json"),
                                  pin, str(root / "transport.json"), str(root / "termination.json")],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        hello = dict(client_id="1" * 32, worker_id="fixture", authority_id="controller", authority_epoch="2" * 32,
                     access_profile=profile, session_principal=PRINCIPAL,
                     release_id=hashlib.sha256(b"snakebridge.runtime-release/1\0" + plan.encode()).hexdigest(),
                     deployment_sha256=pin, codec_version=3,
                     required_capabilities=sorted(["copied", "serial"] + (["scoped_buffer"] if resources else [])),
                     limits=limits, custody_ref=None, session_grant=dict(mode="fixed", grant_ms=15_000,
                         ttl_ms=None, hard_ms=30_000, cleanup_reserve_ms=500), launch_proof=None)
        return child, root, hello

    def packet(self, io, method, body, sequence):
        value = dict(protocol=4, kind="request", method=method, call_id=f"{sequence+1:032x}",
                     delivery_seq=str(sequence), body=body)
        write_all(io, encode(value), time.monotonic() + 5)

    def response(self, io):
        end = time.monotonic() + 5
        header = read_exact(io, 4, end)
        size, = struct.unpack(">I", header)
        self.assertLessEqual(size, 32768)
        return decode(header + read_exact(io, size, end))

    def ledger(self, name):
        path = Path(__file__).resolve().parents[2] / "integration/contracts/fixtures/foundation/effect_ledger.py"
        specification = importlib.util.spec_from_file_location("independent_effect_ledger", path)
        module = importlib.util.module_from_spec(specification)
        specification.loader.exec_module(module)
        ledger = module.EffectLedger(self.root / (name + ".journal"))
        self.addCleanup(ledger.close)
        return ledger

    def authenticated(self, name):
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        listener.settimeout(5)
        self.addCleanup(listener.close)
        child, root, hello = self.installed(name, listener.getsockname()[1], "valid", "trusted_dynamic")
        state = dict(child=child, root=root, io=None, sequence=0)

        def cleanup():
            if state["io"] is not None:
                state["io"].close(time.monotonic())
                state["io"] = None
            if child.poll() is None:
                child.kill()
            child.wait(timeout=5)
            child.stdout.close()
            child.stderr.close()

        self.addCleanup(cleanup)
        peer, _ = listener.accept()
        listener.close()
        config = TransportConfig(kind="tls", role="accept", bind_address="127.0.0.1", advertised_host="127.0.0.1",
            peer_name="service.invalid", credentials=TLSCredentials(str(self.root / "controller.pem"),
                str(self.root / "controller.key"), str(self.root / "ca.pem")), principal_policies={"fixture": PRINCIPAL})
        io = _tls(peer, config, _context(config), time.monotonic() + 5)
        state["io"] = io
        self.packet(io, "hello", hello, 0)
        state["fence"] = self.response(io)["body"]["fence"]
        self.assertEqual(io.peer.version(), "TLSv1.3")
        self.assertEqual(io.peer.selected_alpn_protocol(), "snakepit-guest/4")
        state["evidence"] = dict(native_pid=child.pid, deployment_sha256=hashlib.sha256(
            (root / "manifest.json").read_bytes()).hexdigest(), fence=state["fence"],
            peer_certificate_sha256=hashlib.sha256(io.peer.getpeercert(binary_form=True)).hexdigest(),
            tls=io.peer.version(), alpn=io.peer.selected_alpn_protocol())
        return state

    def reflective(self, state, name, args, *, scope=None, result_policy="copy", receive=True):
        state["sequence"] += 1
        sequence = state["sequence"]
        payload = dict(module="reflection_fixture", path=[name], args=args,
                       kwargs=Extension("python", "dict", []), result_policy=dict(mode=result_policy))
        request = dict(request_id=f"request-{sequence}", attempt_id=f"attempt-{sequence}", budget_ms=5000,
            scope=scope, trace=dict(trace_id="7"*32, span_id="8"*16, parent_span_id=None, trace_flags="00",
                                   tracestate=None, metadata=dict(type="map", value=[])),
            operation=dict(namespace="snakebridge.python/2", name="call", ref=None, payload=to_wire(payload)))
        self.packet(state["io"], "invoke", dict(fence=state["fence"], request=request), sequence)
        if receive:
            outcome = self.response(state["io"])["body"]["outcome"]
            self.assertEqual(outcome["status"], "completed")
            self.assertIsNone(outcome["error"])
            return from_wire(outcome["value"])

    def open_scope(self, state):
        state["sequence"] += 1
        sequence, fence = state["sequence"], state["fence"]
        scope = dict(authority_id=fence["authority_id"], authority_epoch=fence["authority_epoch"],
            domain_id=fence["worker_id"], domain_epoch=fence["domain_epoch"], id="3" * 32,
            owner_id="fixture-owner", generation=0, pool=None)
        request = dict(request_id=f"request-{sequence}", attempt_id=f"attempt-{sequence}", budget_ms=1000,
            scope=None, trace=dict(trace_id="7"*32, span_id="8"*16, parent_span_id=None, trace_flags="00",
                                  tracestate=None, metadata=dict(type="map", value=[])),
            operation=dict(namespace="snakepit.resource", name="open_scope", ref=None, payload=to_wire(scope)))
        self.packet(state["io"], "invoke", dict(fence=fence, request=request), sequence)
        outcome = self.response(state["io"])["body"]["outcome"]
        self.assertEqual(outcome["status"], "completed")
        self.assertEqual(from_wire(outcome["value"]), scope)
        return scope

    def closed(self, state, cleanup="complete", *, send=True):
        if send:
            state["sequence"] += 1
            self.packet(state["io"], "close", dict(fence=state["fence"]), state["sequence"])
        disposition = self.response(state["io"])["body"]["cleanup"]
        self.assertEqual(disposition["state"], cleanup)
        state["io"].close(time.monotonic())
        state["io"] = None
        self.assertEqual(state["child"].wait(timeout=5), 0)
        termination = json.loads((state["root"] / "termination.json").read_text())
        self.assertEqual(termination, dict(first=0 if cleanup == "complete" else 1, second=1))
        self.assertEqual(state["child"].stdout.read(4097), b"")
        stderr = state["child"].stderr.read(4097)
        self.assertLess(len(stderr), 4097)
        self.assertNotIn(b"private foreign finalizer sentinel", stderr)
        state["evidence"].update(root_exit=state["child"].returncode, termination=termination,
                                 cleanup=disposition, stderr_sha256=hashlib.sha256(stderr).hexdigest())
        return disposition

    def native_effect(self, ledger, key, idempotent):
        fixture = Path(__file__).resolve().parents[2] / "integration/contracts/fixtures/python/reflection_fixture.py"
        program = '''import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("foreign", sys.argv[1])
foreign = importlib.util.module_from_spec(spec)
spec.loader.exec_module(foreign)
print(json.dumps(foreign.effect(int(sys.argv[2]), sys.argv[3], sys.argv[4] == "true")))
'''
        result = subprocess.run([sys.executable, "-I", "-B", "-c", program, str(fixture),
                                 str(ledger.port), key, "true" if idempotent else "false"],
                                capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, b"")
        self.assertLess(len(result.stdout), 64)
        return json.loads(result.stdout)

    def test_external_effect_loss_has_no_terminal_result_and_new_attempt_has_application_semantics(self):
        ledger = self.ledger("effect-loss")
        self.foundation_observations = dict(kind="installed-python-effect-loss", histories=[],
            scope="actual SDK2 mTLS source fixture; no BEAM public settlement or Rust/package claim")
        for idempotent in (False, True):
            with self.subTest(idempotent=idempotent):
                key = "business-idempotent" if idempotent else "non-idempotent"
                oracle = self.native_effect(ledger, "oracle-" + key, idempotent)
                observed, _ = ledger.observed()
                self.assertEqual(observed["count"], oracle)
                self.assertEqual(oracle, 1)

                original = self.authenticated("lost-" + key)
                self.reflective(original, "effect", [ledger.port, key, idempotent, True], receive=False)
                observed, _ = ledger.observed()
                self.assertEqual((observed["kind"], observed["key"], observed["count"]), ("effect", key, 1))
                with self.assertRaises((OSError, EOFError)):
                    self.response(original["io"])
                self.assertEqual(original["child"].wait(timeout=5), 67)
                self.assertFalse((original["root"] / "termination.json").exists())
                self.assertEqual([row["count"] for row in ledger.records if row["key"] == key], [1])
                # No missing terminal result is reconstructed from the journal.
                # Only this explicit new process/new SDK session issues attempt 2.
                successor = self.authenticated("explicit-" + key)
                value = self.reflective(successor, "effect", [ledger.port, key, idempotent, False])
                second, _ = ledger.observed()
                self.assertEqual(value, 1 if idempotent else 2)
                self.assertEqual(second["count"], value)
                self.assertEqual(self.reflective(successor, "identity", ["same-session"]), "same-session")
                self.closed(successor)
                self.assertEqual(len([row for row in ledger.records if row["key"] == key]), 2)
                self.foundation_observations["histories"].append(dict(idempotent=idempotent,
                    oracle=oracle, original=dict(original["evidence"], root_exit=67, terminal_result="not_observed"),
                    successor=successor["evidence"], new_attempt_result=value,
                    effects=[dict(row) for row in ledger.records if row["key"] == key]))
        self.foundation_observations["journal"] = dict(records=list(ledger.records),
            sha256=hashlib.sha256(ledger.path.read_bytes()).hexdigest())

    def test_known_copied_result_survives_held_failed_finalizer_and_independent_sibling_progress(self):
        ledger = self.ledger("failed-finalizer")
        self.foundation_observations = dict(kind="installed-python-finalizer-debt", histories=[],
            scope="actual original child and foreign finalizer; no custody or whole EXP-D/E claim")
        for lose_connection in (False, True):
            with self.subTest(lose_connection=lose_connection):
                key = "lost-controller" if lose_connection else "observed-cleanup"
                original = self.authenticated("finalizer-" + key)
                scope = self.open_scope(original)
                handle = self.reflective(original, "AdverseCursor", [ledger.port, key, True, True],
                                         scope=scope, result_policy="ref")
                self.assertIs(type(handle), Handle)
                self.assertEqual(handle.kind, "iterator")
                copied = self.reflective(original, "identity", [["known", 7]])
                self.assertEqual(copied, ["known", 7])
                original["sequence"] += 1
                self.packet(original["io"], "close", dict(fence=original["fence"]), original["sequence"])
                mutation, release = ledger.observed()
                self.assertEqual((mutation["kind"], mutation["key"], mutation["count"]), ("finalizer", key, 1))
                self.assertIsNone(original["child"].poll(), "close acceptance is not original foreign retirement")
                if lose_connection:
                    original["io"].close(time.monotonic())
                    original["io"] = None
                    self.assertIsNone(original["child"].poll(), "controller close must not reclaim external native custody")
                sibling = self.authenticated("sibling-" + key)
                self.assertEqual(self.reflective(sibling, "identity", ["independently-alive"]), "independently-alive")
                self.closed(sibling)
                self.assertIsNone(original["child"].poll(), "sibling completion cannot retire the held original")
                self.assertEqual(copied, ["known", 7])
                release.set()
                if lose_connection:
                    self.assertEqual(original["child"].wait(timeout=5), 0)
                    self.assertEqual(json.loads((original["root"] / "termination.json").read_text()), dict(first=1, second=1))
                    self.assertEqual(original["child"].stdout.read(4097), b"")
                    stderr = original["child"].stderr.read(4097)
                    self.assertIn(b"cleanup=Unresolved", stderr)
                    self.assertNotIn(b"private foreign finalizer sentinel", stderr)
                    self.assertLess(len(stderr), 4097)
                else:
                    self.assertEqual(self.closed(original, "unresolved", send=False)["reason_code"], "finalizer_failed")
                self.assertEqual([row["count"] for row in ledger.records if row["key"] == key], [1])
                self.assertEqual(copied, ["known", 7])
                self.foundation_observations["histories"].append(dict(connection_lost=lose_connection,
                    original=original["evidence"], original_root_exit=original["child"].returncode,
                    original_termination=json.loads((original["root"] / "termination.json").read_text()),
                    copied_result=copied, sibling=sibling["evidence"], finalizer=mutation,
                    barriers=["durable_finalizer_entry", "original_native_alive", "sibling_completed",
                              "original_native_still_alive", "foreign_finalizer_released", "original_root_waited"],
                    debt="unresolved_original_foreign_finalizer"))
        self.foundation_observations["journal"] = dict(records=list(ledger.records),
            sha256=hashlib.sha256(ledger.path.read_bytes()).hexdigest())

    def case(self, mode):
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        listener.settimeout(5)
        child, root, hello = self.installed(mode, listener.getsockname()[1], mode)
        io = None
        try:
            peer, _ = listener.accept()
            config = TransportConfig(kind="tls", role="accept", bind_address="127.0.0.1", advertised_host="127.0.0.1",
                peer_name="service.invalid", credentials=TLSCredentials(str(self.root / "controller.pem"),
                    str(self.root / "controller.key"), str(self.root / "ca.pem")), principal_policies={"fixture": PRINCIPAL})
            try:
                io = _tls(peer, config, _context(config), time.monotonic() + 5)
            except OSError:
                self.assertEqual(mode, "wrong_tls_peer")
            if mode == "wrong_tls_peer":
                if io is not None:
                    with self.assertRaises((OSError, EOFError)):
                        self.response(io)
            elif mode == "missing_hello":
                io.close(time.monotonic())
                io = None
            else:
                if mode == "wrong_principal":
                    hello["session_principal"] = dict(PRINCIPAL, subject="unapproved-controller")
                self.packet(io, "hello", hello, 0)
                if mode == "wrong_principal":
                    with self.assertRaises((OSError, EOFError)):
                        self.response(io)
                else:
                    ready = self.response(io)
                    fence = ready["body"]["fence"]
                    self.assertEqual(ready["method"], "hello")
                    self.assertEqual(io.peer.version(), "TLSv1.3")
                    self.assertEqual(io.peer.selected_alpn_protocol(), "snakepit-guest/4")
                    for seq, namespace in enumerate(("snakebridge.python/2", "app.authenticated/1", "app.authenticated/1"), 1):
                        request = dict(request_id=f"request-{seq}", attempt_id=f"attempt-{seq}", budget_ms=1000, scope=None,
                            trace=dict(trace_id="7"*32, span_id="8"*16, parent_span_id=None, trace_flags="00", tracestate=None,
                                       metadata=dict(type="map", value=[])),
                            operation=dict(namespace=namespace, name="sum", ref=None, payload=to_wire([4, 3, -2])))
                        self.packet(io, "invoke", dict(fence=fence, request=request), seq)
                        response = self.response(io)
                        if seq == 1:
                            self.assertEqual(response["body"]["dispatch"], "not_dispatched")
                            self.assertEqual(response["body"]["error"]["code"], "admission_denied")
                        else:
                            self.assertEqual(response["body"]["outcome"]["status"], "completed")
                            self.assertEqual(from_wire(response["body"]["outcome"]["value"]), 5)
                    self.packet(io, "close", dict(fence=fence), 4)
                    self.assertEqual(self.response(io)["body"]["cleanup"], {"state": "complete"})
            if io is not None:
                io.close(time.monotonic())
                io = None
            self.assertEqual(child.wait(timeout=5), 0)
            stdout, stderr = child.stdout.read(4097), child.stderr.read(4097)
            self.assertEqual(stdout, b"", "protocol or arbitrary diagnostics leaked to process stdout")
            self.assertLess(len(stderr), 4097)
            termination = json.loads((root / "termination.json").read_text())
            self.assertEqual(termination, {"first": 0 if mode == "valid" else 1, "second": 1})
            marker = root / "site-packages/effects"
            if mode == "valid":
                self.assertEqual(marker.read_text().splitlines(), ["import", "factory", "invoke", "invoke"])
            else:
                self.assertFalse(marker.exists(), "foreign import/factory occurred before authenticated Hello")
        finally:
            listener.close()
            if io is not None:
                io.close(time.monotonic())
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)
            child.stdout.close()
            child.stderr.close()

    def test_authenticated_session_is_one_use_and_same_session_calls_reuse_factory(self):
        self.case("valid")

    def test_failed_and_missing_authentication_cannot_import_the_installed_application(self):
        for mode in ("wrong_tls_peer", "wrong_principal", "missing_hello"):
            with self.subTest(mode=mode):
                self.case(mode)

    def test_trusted_dynamic_tls_history_matches_independent_native_and_one_use(self):
        actions = [dict(kind="box", values=[1]), dict(kind="cursor", values=[2]),
                   dict(kind="kwargs", omit=True, value=None, pairs=[["omega", 2], ["alpha", 1]]),
                   dict(kind="kwargs", omit=False, value=None, pairs=[["alpha", 1], ["omega", 2]])]
        actions += [dict(kind="rich", name=name) for name in ("bigint", "bytes", "tuple", "dict", "set", "frozenset", "nan")]
        actions += [dict(kind="alias", index=0), dict(kind="append", index=1, value=3), dict(kind="attr", index=0),
                    dict(kind="next", index=0), dict(kind="next", index=0), dict(kind="next", index=0),
                    dict(kind="release", index=0), dict(kind="attr", index=1), dict(kind="error")]
        source = Path(__file__).resolve().parents[2] / "integration/contracts/fixtures"
        history = self.root / "history.json"
        history.write_text(json.dumps(dict(schema="snakebridge.reflection.history/1", actions=actions)))
        native_path = self.root / "native.json"
        native = subprocess.run([sys.executable, "-I", "-B", str(source / "foundation/native_reflection.py"),
            "--library", str(source / "python/reflection_fixture.py"), "--input", str(history), "--output", str(native_path)],
            capture_output=True, timeout=5)
        self.assertEqual(native.returncode, 0, native.stderr.decode())
        self.assertLess(len(native.stdout) + len(native.stderr), 4096)
        expected = json.loads(native_path.read_text())
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        listener.settimeout(5)
        child, root, hello = self.installed("trusted", listener.getsockname()[1], "valid", "trusted_dynamic")
        io = None
        try:
            peer, _ = listener.accept()
            config = TransportConfig(kind="tls", role="accept", bind_address="127.0.0.1", advertised_host="127.0.0.1",
                peer_name="service.invalid", credentials=TLSCredentials(str(self.root / "controller.pem"),
                    str(self.root / "controller.key"), str(self.root / "ca.pem")), principal_policies={"fixture": PRINCIPAL})
            io = _tls(peer, config, _context(config), time.monotonic() + 5)
            self.packet(io, "hello", hello, 0)
            fence = self.response(io)["body"]["fence"]
            sequence = 0

            def invoke(name, payload, scope=None, namespace="snakebridge.python/2"):
                nonlocal sequence
                sequence += 1
                request = dict(request_id=f"request-{sequence}", attempt_id=f"attempt-{sequence}", budget_ms=1000,
                    scope=scope, trace=dict(trace_id="7"*32, span_id="8"*16, parent_span_id=None, trace_flags="00",
                        tracestate=None, metadata=dict(type="map", value=[])),
                    operation=dict(namespace=namespace, name=name, ref=None, payload=to_wire(payload)))
                self.packet(io, "invoke", dict(fence=fence, request=request), sequence)
                response = self.response(io)["body"]
                if response.get("dispatch") == "not_dispatched":
                    return dict(status="rejected", error=response["error"]["code"], value=None)
                outcome = response["outcome"]
                return dict(status=outcome["status"], error=outcome["error"]["code"] if outcome["error"] else None,
                            value=from_wire(outcome["value"]))

            def call(name, path, args, scope=None, receiver=None, pairs=(), policy="copy"):
                payload = dict(path=[path], args=args, kwargs=Extension("python", "dict", list(pairs)),
                               result_policy=dict(mode=policy))
                payload["receiver" if receiver is not None else "module"] = receiver if receiver is not None else "reflection_fixture"
                return invoke(name, payload, scope)

            def normalize(value):
                if type(value) is Handle:
                    return dict(handle_kind=value.kind)
                if type(value) is Bytes:
                    return dict(bytes_hex=value.data.hex())
                if type(value) is Extension:
                    items = normalize(value.value)
                    if value.name in ("set", "frozenset"):
                        items.sort(key=lambda item: json.dumps(item, sort_keys=True, separators=(",", ":")))
                    return dict(extension=value.name, value=items)
                if type(value) is int:
                    return dict(integer=str(value))
                if type(value) is list:
                    return list(map(normalize, value))
                if type(value) is dict:
                    return {key: normalize(item) for key, item in value.items()}
                return value

            scope = dict(authority_id=fence["authority_id"], authority_epoch=fence["authority_epoch"],
                domain_id=fence["worker_id"], domain_epoch=fence["domain_epoch"], id="3" * 32, owner_id="owner", generation=0, pool=None)
            self.assertEqual(invoke("open_scope", scope, namespace="snakepit.resource")["value"], scope)
            boxes, cursors, observations = [], [], []
            rich = dict(bigint=10 ** 90 + 7, bytes=Bytes(b"\x00\xff"), tuple=Extension("python", "tuple", [3, None]),
                dict=Extension("python", "dict", [["z", 1], [7, "integer-key"]]),
                set=Extension("python", "set", [2, 1]), frozenset=Extension("python", "frozenset", [2, 1]),
                nan=Extension("python", "float", "nan"))
            for action in actions:
                kind = action["kind"]
                if kind in ("box", "cursor"):
                    result = call("construct", "Box" if kind == "box" else "Cursor", [action["values"]], scope, policy="ref")
                    (boxes if kind == "box" else cursors).append(result["value"])
                elif kind == "kwargs":
                    result = call("call", "echo", [] if action["omit"] else [action["value"]], scope, pairs=action["pairs"])
                elif kind == "rich":
                    result = call("call", "identity", [rich[action["name"]]], scope)
                elif kind == "alias":
                    boxes.append(boxes[action["index"]])
                    observations.append(dict(status="completed", error=None, value=dict(alias=action["index"])))
                    continue
                elif kind in ("attr", "append"):
                    result = call("attr" if kind == "attr" else "method", "values" if kind == "attr" else "append",
                                  [] if kind == "attr" else [action["value"]], scope, boxes[action["index"]])
                elif kind == "next":
                    result = invoke("next", dict(receiver=cursors[action["index"]], args=[], kwargs={}), scope)
                elif kind == "release":
                    result = invoke("release", [boxes[action["index"]]], scope, namespace="snakepit.resource")
                else:
                    self.assertEqual(kind, "error")
                    result = call("call", "fail", [], scope)
                observations.append(dict(result, value=normalize(result["value"])))
            before = call("call", "stats", [], scope)["value"]
            self.assertEqual(invoke("close_scope", None, scope, namespace="snakepit.resource"), dict(status="completed", error=None, value=None))
            after = call("call", "stats", [])["value"]
            actual = dict(schema="snakebridge.reflection.observation/1", observations=observations,
                live_before_close=0, live_after_close=0, native_stats_before=before, native_stats_after=after, cleanup="complete")
            self.assertEqual(actual, expected)
            self.packet(io, "close", dict(fence=fence), sequence + 1)
            self.assertEqual(self.response(io)["body"]["cleanup"], {"state": "complete"})
            io.close(time.monotonic())
            io = None
            self.assertEqual(child.wait(timeout=5), 0)
            self.assertEqual(json.loads((root / "termination.json").read_text()), dict(first=0, second=1))
            self.assertFalse((root / "site-packages/effects").exists(), "trusted reflection imported constrained assembly")
            self.assertEqual(child.stdout.read(4097), b"")
            self.assertLess(len(child.stderr.read(4097)), 4097)
        finally:
            listener.close()
            if io is not None:
                io.close(time.monotonic())
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)
            child.stdout.close()
            child.stderr.close()


if __name__ == "__main__":
    unittest.main()
