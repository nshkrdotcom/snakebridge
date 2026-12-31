import importlib.util
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2] / "priv" / "python"


class ObserverTests(unittest.TestCase):
    def test_duplicate_singleton_options_refuse_before_foreign_import(self):
        for options in [("--module", "different"), ("--surface", "linked", "--surface", "full"),
                        ("--timeout-ms", "10", "--timeout-ms", "20")]:
            with self.subTest(options=options):
                result = self.run_observer("raise RuntimeError('FOREIGN_IMPORT_MUST_NOT_RUN')\n", *options)
                self.assertEqual(result.returncode, 2)
                self.assertIn("duplicate singleton option", result.stderr)
                self.assertNotIn("FOREIGN_IMPORT_MUST_NOT_RUN", result.stderr)

    def run_observer(self, source, *args, stub=None):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "observed_fixture.py").write_bytes(source.encode("utf-8"))
            if stub is not None:
                package = Path(directory, "observed_fixture-stubs")
                package.mkdir()
                (package / "__init__.pyi").write_bytes(stub.encode())
                (package / "py.typed").write_bytes(b"partial\n")
            environment = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", PYTHONPATH=os.pathsep.join([str(ROOT), directory]))
            return subprocess.run(
                [sys.executable, "-m", "snakebridge_observe", "--owner-receipt", str(Path(directory, "owner.json")), "--module", "observed_fixture", *args],
                env=environment, encoding="utf-8", capture_output=True, timeout=5,
            )

    def test_linked_surface_reports_interpreter_digest_and_search_paths(self):
        result = self.run_observer("def convert(s, *, limit: int = 1): return s",
                                   "--surface", "linked")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(len(data["interpreter_sha256"]), 64)
        self.assertIsInstance(data["search_paths"], list)
        self.assertTrue(len(data["search_paths"]) >= 1)
        self.assertEqual(data["symbols"][0]["identity"], ["observed_fixture", "convert"])

    def test_none_static_receiver_and_constructor_shape(self):
        result = self.run_observer(
            "literal_none = None\nclass Demo:\n    @staticmethod\n    def static(self, *, option=None):\n        return self\n",
            "--symbol", "literal_none", "--symbol", "Demo.static",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["schema"], "snakebridge.observation/2")
        constant, static = data["symbols"]
        self.assertEqual(constant["kind"], "get")
        self.assertEqual(static["kind"], "static_method")
        parameters = static["signatures"][0]["parameters"]
        self.assertEqual(parameters[0]["name"], "self")
        self.assertEqual(parameters[1]["default"], {"status": "literal", "value": None})

    def test_import_timeout_is_an_explicit_failure(self):
        result = self.run_observer("import threading\nthreading.Event().wait()\n", "--symbol", "absent", "--timeout-ms", "50")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("observation_timeout", result.stderr)

    def test_import_output_is_bounded(self):
        result = self.run_observer("print('x' * 1000000)\nvalue = 4\n", "--symbol", "value", "--max-output-bytes", "4096")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("observation_output_limit", result.stderr)

    def test_environment_evidence_records_content_without_host_paths(self):
        source = "def echo(value=None):\n    return value\n"
        pin = "a" * 64
        result = self.run_observer(source, "--symbol", "echo", "--manifest-sha256", pin)
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads(result.stdout)["environment"]
        self.assertEqual(evidence["schema"], "snakebridge.environment/1")
        self.assertEqual(evidence["manifest_sha256"], pin)
        self.assertEqual(evidence["stubs"], "not_observed")
        self.assertEqual(evidence["python"]["implementation"], sys.implementation.name)
        self.assertEqual(evidence["python"]["cache_tag"], sys.implementation.cache_tag)
        self.assertTrue(evidence["python"]["soabi"])
        selected = next(item for item in evidence["modules"] if item["identity"] == ["observed_fixture"])
        self.assertEqual(selected["origin"], "file")
        self.assertEqual(selected["content_sha256"], hashlib.sha256(source.encode()).hexdigest())
        self.assertNotIn("/", json.dumps(evidence).replace("snakebridge.environment/1", ""))
        changed = self.run_observer(source + "# implementation changed\n", "--symbol", "echo")
        self.assertEqual(changed.returncode, 0, changed.stderr)
        changed_evidence = json.loads(changed.stdout)["environment"]
        self.assertNotEqual(evidence["modules"], changed_evidence["modules"])

    def test_unavailable_module_file_is_recorded_as_unknown(self):
        result = self.run_observer("__spec__.origin = None\nvalue = 4\n", "--symbol", "value")
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads(result.stdout)["environment"]
        self.assertEqual(evidence["modules"][0]["content_sha256"], "unknown")
        self.assertEqual(evidence["manifest_sha256"], "unknown")

    def test_function_docs_are_observed_as_text_without_evaluating_custom_descriptors(self):
        result = self.run_observer(
            'def documented(value):\n    """Literal docs λ and #{not_elixir}."""\n    return value\n'
            'class Callable:\n    @property\n    def __doc__(self):\n        raise AssertionError("doc descriptor ran")\n'
            '    def __call__(self, value):\n        return value\ncustom = Callable()\n',
            "--symbol", "documented", "--symbol", "custom",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        observation = json.loads(result.stdout)
        self.assertEqual(observation["failures"], [])
        symbol, custom = observation["symbols"]
        self.assertEqual(symbol.get("doc"), "Literal docs λ and #{not_elixir}.")
        self.assertNotIn("doc", custom)

    def test_native_descriptor_is_receiver_bound(self):
        result = self.run_observer("Demo = list\n", "--symbol", "Demo.append")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["symbols"][0]["kind"], "method")
        parameters = data["symbols"][0]["signatures"][0]["parameters"]
        self.assertEqual([parameter["name"] for parameter in parameters], ["object"])

    def test_extra_symbol_and_non_all_receiver_are_observed_while_private_ignored(self):
        source = (
            "__all__ = ['listed']\n"
            "def listed(x: int) -> int:\n    return x\n"
            "def unlisted_pub(x: int) -> int:\n    return x + 1\n"
            "def _private(x: int) -> int:\n    return x\n"
            "class Helper:\n"
            "    def ping(self) -> int:\n        return 7\n"
        )
        result = self.run_observer(
            source,
            "--surface", "linked",
            "--extra-symbol", "unlisted_pub",
            "--extra-symbol", "_private",
            "--receiver", "Helper",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        names = [".".join(item["identity"][1:]) for item in data["symbols"]]
        self.assertIn("listed", names)
        self.assertIn("unlisted_pub", names)
        self.assertIn("Helper", names)
        self.assertIn("Helper.ping", names)
        self.assertNotIn("_private", names)


if __name__ == "__main__":
    unittest.main()
