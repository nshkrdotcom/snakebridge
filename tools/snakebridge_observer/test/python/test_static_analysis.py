"""Tests for author-time `griffe` + typeshed + batched `mypy` + `stubtest` static analysis."""
from pathlib import Path
import sys
import sysconfig
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2] / "priv" / "python"
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from snakebridge_observe import static_analysis as sa


class StaticAnalysisTests(unittest.TestCase):
    def test_descriptor_kind_preserves_static_self_and_binds_nonconventional_receiver_names(self):
        with tempfile.TemporaryDirectory() as td:
            source = Path(td) / "descriptor_shapes.py"
            source.write_text(
                "raise RuntimeError('static inspection must not execute this module')\n"
                "class Public:\n"
                "    @staticmethod\n"
                "    def literal(self: str) -> str: return self\n"
                "    @classmethod\n"
                "    def create(klass, value: int) -> int: return value\n"
                "    def ordinary(instance, value: int) -> int: return value\n",
                encoding="utf-8")
            observed = sa.extract_module_griffe("descriptor_shapes", [td], allow_inspection=False)
            self.assertTrue(observed["loaded"])
            items = observed["items"]
            self.assertEqual([p["name"] for p in items["Public.literal"]["parameters"]], ["self"])
            self.assertEqual([p["name"] for p in items["Public.create"]["parameters"]], ["value"])
            self.assertEqual([p["name"] for p in items["Public.ordinary"]["parameters"]], ["value"])
            self.assertEqual(items["Public.literal"]["eligibility"], "direct")
            self.assertEqual(items["Public.create"]["eligibility"], "direct")
            self.assertEqual(items["Public.ordinary"]["eligibility"], "needs_handle")

    def test_stdlib_single_file_typeshed_merge_for_gzip(self):
        stdlib = sysconfig.get_path("stdlib")
        data = sa.extract_module_griffe("gzip", [stdlib])
        self.assertTrue(data["loaded"])
        self.assertEqual(data["source_kind"], "typeshed")
        open_item = data["items"]["open"]
        self.assertGreaterEqual(len(open_item["overloads"]), 4)
        self.assertTrue(len(open_item["doc"]) > 20)

    def test_static_extract_zero_code_execution_and_symbolic_sentinel_defaults(self):
        with tempfile.TemporaryDirectory() as td:
            pkg = Path(td) / "inert_pkg"
            pkg.mkdir()
            (pkg / "__init__.py").write_text(
                'raise RuntimeError("must never execute third-party code during static discovery")\n'
                "_UNSET = object()\n"
                "def fetch(url: str, *, timeout: float | None = _UNSET) -> bytes:\n"
                "    return b''\n",
                encoding="utf-8",
            )
            data = sa.extract_module_griffe("inert_pkg", [td], allow_inspection=False)
            self.assertTrue(data["loaded"])
            fetch = data["items"]["fetch"]
            self.assertEqual(fetch["returns_raw"], "bytes")
            timeout_p = fetch["parameters"][1]
            self.assertTrue(timeout_p["has_default"])
            self.assertEqual(timeout_p["default_repr"], "_UNSET")

    def test_mypy_oracle_resolves_overloads_bool_split_and_catchall_guardrail(self):
        with tempfile.TemporaryDirectory() as td:
            pkg = Path(td) / "ov_pkg"
            pkg.mkdir()
            (pkg / "__init__.py").write_text(
                "from typing import Literal, overload\n"
                "@overload\n"
                "def parse(x: int) -> str: ...\n"
                "@overload\n"
                "def parse(x: str) -> bytes: ...\n"
                "def parse(x: int | str) -> str | bytes:\n"
                "    return str(x) if isinstance(x, int) else x.encode()\n"
                "@overload\n"
                "def toggle(flag: Literal[True]) -> int: ...\n"
                "@overload\n"
                "def toggle(flag: Literal[False]) -> None: ...\n"
                "def toggle(flag: bool) -> int | None:\n"
                "    return 1 if flag else None\n",
                encoding="utf-8",
            )
            res = sa.run_mypy_oracle(
                sys.executable,
                [
                    {"id": "ov_pkg.parse.int", "module": "ov_pkg", "symbol": "parse", "positional": ["int"]},
                    {"id": "ov_pkg.parse.str", "module": "ov_pkg", "symbol": "parse", "positional": ["str"]},
                    {"id": "ov_pkg.parse.bad", "module": "ov_pkg", "symbol": "parse", "positional": ["float"]},
                    {
                        "id": "ov_pkg.toggle.dyn",
                        "module": "ov_pkg",
                        "symbol": "toggle",
                        "keywords": {"flag": "bool"},
                        "split_bool_kw": "flag",
                    },
                    {
                        "id": "gzip.open.rb",
                        "module": "gzip",
                        "symbol": "open",
                        "positional": ["str", 'Literal["rb"]'],
                        "literal_discriminants": ["rb"],
                    },
                    {
                        "id": "gzip.open.bad",
                        "module": "gzip",
                        "symbol": "open",
                        "positional": ["str", 'Literal["rb"]'],
                        "keywords": {"encoding": "str"},
                        "literal_discriminants": ["rb"],
                    },
                ],
                search_paths=[td],
            )
            self.assertTrue(res["ok"])
            r = res["results"]
            self.assertTrue(r["ov_pkg.parse.int"]["ok"])
            self.assertEqual(r["ov_pkg.parse.int"]["revealed_normalized"], ["string"])
            self.assertEqual(r["ov_pkg.parse.str"]["revealed_normalized"], ["bytes"])
            self.assertFalse(r["ov_pkg.parse.bad"]["ok"])
            self.assertTrue(r["ov_pkg.toggle.dyn"]["ok"])
            self.assertEqual(set(r["ov_pkg.toggle.dyn"]["revealed_normalized"]), {"i64", "null"})
            self.assertEqual(r["ov_pkg.toggle.dyn"]["overload_policy"], "union_fallback")
            self.assertEqual(r["gzip.open.rb"]["revealed_raw"], ["gzip.GzipFile"])
            self.assertEqual(r["gzip.open.rb"]["warnings"], [])
            self.assertTrue(
                any(w["reason"] == "catchall_overload_fallback" for w in r["gzip.open.bad"]["warnings"])
            )

    def test_missing_import_is_not_a_monomorphic_call(self):
        projection = dict(id="bad", module="sb_nonexistent_734", symbol="missing",
                          positional=[], keywords={})
        self.assertFalse(sa.run_mypy_oracle(sys.executable, [projection])["ok"])

    def test_stubtest_catches_stub_runtime_drift(self):
        with tempfile.TemporaryDirectory() as td:
            pkg = Path(td) / "drift_pkg"
            pkg.mkdir()
            (pkg / "__init__.py").write_text(
                'def drifted(a: int, b: str = "runtime") -> str: return b\n',
                encoding="utf-8",
            )
            (pkg / "__init__.pyi").write_text(
                'def drifted(a: int, b: str = "stub", extra: bool = False) -> str: ...\n',
                encoding="utf-8",
            )
            res = sa.run_stubtest_drift(sys.executable, "drift_pkg", search_paths=[td])
            self.assertTrue(res["checked"])
            self.assertGreaterEqual(len(res["drifts"]), 2)
            self.assertTrue(all(d["symbol"] == "drift_pkg.drifted" for d in res["drifts"]))

    def test_mypy_oracle_method_receiver_optional_and_generator_stream(self):
        from snakebridge_observe import worker

        res = sa.run_mypy_oracle(
            sys.executable,
            [
                {
                    "id": "ast.parse",
                    "module": "ast",
                    "symbol": "parse",
                    "positional": ["str"],
                    "keywords": {},
                },
                {
                    "id": "xml.etree.ElementTree.Element.get",
                    "module": "xml.etree.ElementTree",
                    "symbol": "Element.get",
                    "receiver": "xml.etree.ElementTree.Element",
                    "positional": ["str"],
                    "keywords": {},
                },
            ],
        )
        self.assertTrue(res["ok"])
        r = res["results"]
        self.assertTrue(r["ast.parse"]["ok"])
        self.assertEqual(r["ast.parse"]["overload_policy"], "monomorphic")
        self.assertEqual(r["ast.parse"]["revealed_raw"], ["ast.Module"])
        self.assertTrue(r["xml.etree.ElementTree.Element.get"]["ok"])
        self.assertEqual(r["xml.etree.ElementTree.Element.get"]["overload_policy"], "monomorphic")
        self.assertEqual(r["xml.etree.ElementTree.Element.get"]["revealed_normalized"], ["str | None"])

        import types

        mod = types.ModuleType("sb_gen_mod")
        exec("def gen(n: int):\n    yield n\n", mod.__dict__)
        obs = worker.observe(mod, "gen")
        self.assertEqual(obs["activity"], "stream")


if __name__ == "__main__":
    unittest.main()
