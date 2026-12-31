"""The fixed constrained-service assembly is pinned and factory-lazy.

Each execution gets its own process because the production assembly is one-use
process state. These tests never restore/reuse a production one-use permit.
"""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from snakebridge_guest.launch import _assembly_source


class InstalledApplication(unittest.TestCase):
    def test_missing_changed_and_wrong_source_pin_never_import(self):
        with tempfile.TemporaryDirectory(prefix="bridge-application-") as directory:
            root = Path(directory).resolve()
            body = b"raise AssertionError('import must not occur during validation')\n"
            path = root / "snakebridge_application.py"
            path.write_bytes(body)
            digest = hashlib.sha256(body).hexdigest()
            source, observed = _assembly_source({"site": "site-packages", "files": {path.name: digest}}, root)
            self.assertEqual((source, observed), (path, body))
            for files in ({}, {path.name: "0" * 64}, {"other.py": digest}):
                with self.assertRaises(ValueError):
                    _assembly_source({"site": "site-packages", "files": files}, root)
            path.unlink()
            with self.assertRaises(OSError):
                _assembly_source({"site": "site-packages", "files": {path.name: digest}}, root)

    def test_factory_order_strict_result_and_irreversible_import_in_fresh_process(self):
        import snakebridge_guest
        import snakepit_guest
        imports = [str(Path(module.__file__).resolve().parents[1]) for module in (snakebridge_guest, snakepit_guest)]
        program = r'''
import json, sys
sys.path[:0] = json.loads(sys.argv[1])
from pathlib import Path
from types import SimpleNamespace
from snakebridge_guest.launch import _assembly_source, _application_adapters
root, expected, mode = Path(sys.argv[2]), sys.argv[3], sys.argv[4]
source = _assembly_source({"site":"site-packages", "files":{"snakebridge_application.py":expected}}, root)
marker = root / "marker"
assert not marker.exists(), "validation imported application"
if mode == "unauthenticated":
    assert "snakebridge_application" not in sys.modules
    print("not_imported")
else:
    context = SimpleNamespace(access_profile="constrained_service")
    try:
        result = _application_adapters(context, source)
    except (ValueError, RuntimeError) as failure:
        assert mode in ("bad-result", "factory-failure"), failure
    else:
        assert mode == "valid" and type(result) is tuple and len(result) == 1
    assert marker.read_text().splitlines() == ["import", "factory"]
    try:
        _application_adapters(context, source)
    except ValueError:
        pass
    else:
        raise AssertionError("fixed assembly revived")
    assert marker.read_text().splitlines() == ["import", "factory"]
    print("one_import_one_factory")
'''
        for mode in ("unauthenticated", "valid", "bad-result", "factory-failure"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory(prefix="bridge-factory-") as directory:
                root = Path(directory).resolve()
                end = "return (object(),)" if mode in ("valid", "unauthenticated") else (
                    "return [object()]" if mode == "bad-result" else "raise RuntimeError('factory failed')")
                source = ("from pathlib import Path\n"
                          "marker=Path(__file__).with_name('marker')\n"
                          "marker.write_text('import\\n')\n"
                          "def create_adapters(context):\n"
                          "    with marker.open('a') as out: out.write('factory\\n')\n"
                          f"    {end}\n").encode()
                (root / "snakebridge_application.py").write_bytes(source)
                done = subprocess.run([sys.executable, "-I", "-B", "-c", program,
                    json.dumps(imports), str(root), hashlib.sha256(source).hexdigest(), mode],
                    capture_output=True, check=False, timeout=10)
                self.assertEqual(done.returncode, 0, done.stderr.decode())
                self.assertLess(len(done.stdout) + len(done.stderr), 4096)

    def test_service_preflight_precedes_author_prepare_effect(self):
        from snakebridge_guest.guest import Guest
        from snakebridge_guest.values import Handle
        effects = []

        class Adapter:
            def namespaces(self):
                return ("app.boundary/1",)

            def prepare(self, name, payload):
                effects.append("prepare")
                raise RuntimeError("author preparation can effect")

            def invoke(self, prepared):
                effects.append("invoke")
                return prepared

        guest = Guest("worker", "incarnation", capacity=0, scope_capacity=0,
                      trust_profile="constrained_service", adapters=(Adapter(),))
        operation = {"namespace": "app.boundary/1", "name": "call", "ref": None,
                     "payload": Handle(authority_id="authority", authority_epoch="epoch", domain_id="worker",
                        domain_epoch="incarnation", scope_id="scope", scope_generation=0,
                        owner_id="owner", id="token", kind="object")}
        staged = guest.stage_operation(operation, None, 1000)
        self.assertEqual(staged.outcome["status"], "rejected")
        self.assertEqual(effects, [])
        guest.abort(staged)
        operation["payload"] = {"copied": 7}
        staged = guest.stage_operation(operation, None, 1000)
        self.assertEqual(staged.outcome["status"], "completed")
        self.assertEqual(staged.outcome["error"]["code"], "python_exception")
        self.assertEqual(effects, ["prepare"])
        guest.abort(staged)
