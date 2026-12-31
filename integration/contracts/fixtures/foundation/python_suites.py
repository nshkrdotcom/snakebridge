"""Run the actual checkout semantic regressions under the selected Python3.13.

This is source qualification, not installed-package evidence. Imports and test
files are pinned explicitly; DIST-C05 owns the independent installed witness.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import unittest


class Result(unittest.TextTestResult):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.observed = []
        self.by_id = {}

    def startTest(self, test):
        super().startTest(test)
        record = {"id": test.id(), "state": "running"}
        self.observed.append(record)
        self.by_id[test.id()] = record

    def observe(self, test, state, error=None):
        record = self.by_id[test.id()]
        record["state"] = state
        if error is not None:
            record["failure"] = self._exc_info_to_string(error, test)[-16384:]

    def addSuccess(self, test):
        super().addSuccess(test)
        self.observe(test, "passed")

    def addFailure(self, test, error):
        super().addFailure(test, error)
        self.observe(test, "failed", error)

    def addError(self, test, error):
        super().addError(test, error)
        self.observe(test, "error", error)

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        self.observe(test, "skipped")

    def addSubTest(self, test, subtest, error):
        super().addSubTest(test, subtest, error)
        if error is not None:
            self.observe(test, "failed", error)
            failures = self.by_id[test.id()].setdefault("subtests", [])
            if len(failures) < 64:
                failures.append({"id": str(subtest)[:4096],
                                 "failure": self._exc_info_to_string(error, subtest)[-16384:]})

    def stopTest(self, test):
        observations = getattr(test, "foundation_observations", None)
        if observations is not None:
            encoded = json.dumps(observations, sort_keys=True, separators=(",", ":"), allow_nan=False)
            if len(encoded.encode()) > 262144:
                self.by_id[test.id()].update(state="error", failure="retained observation limit")
            else:
                self.by_id[test.id()]["observations"] = observations
        super().stopTest(test)


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--bridge", required=True)
    parser.add_argument("--pit", required=True)
    parser.add_argument("--output", required=True)
    words = sys.argv[1:]
    words = words[:words.index("--")] if "--" in words else words
    singletons = [word.partition("=")[0] for word in words if word.startswith("--")]
    if len(singletons) != len(set(singletons)):
        parser.error("duplicate singleton option")
    options = parser.parse_args()
    if sys.version_info < (3, 13):
        raise RuntimeError("Python3.13 or later required")
    bridge, pit = Path(options.bridge).resolve(), Path(options.pit).resolve()
    roots = [bridge / "python/src", pit / "python/src"]
    sys.path[:0] = list(map(str, roots))
    import snakebridge_guest
    import snakepit_guest
    for module, root in zip([snakebridge_guest, snakepit_guest], roots):
        if not Path(module.__file__).resolve().is_relative_to(root):
            raise RuntimeError("substituted SDK source")
    def sources():
        return {name: [{"path": path.relative_to(root).as_posix(), "bytes": path.stat().st_size,
                       "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
                      for path in sorted(root.rglob("*.py"))]
                for name, root in zip(("snakebridge", "snakepit"), roots)}
    files = ["core/snakebridge_runtime/test/python/test_guest.py",
             "core/snakebridge_runtime/test/python/test_linked_contract.py",
             "python/tests/test_linked.py", "python/tests/test_foundation.py",
             "python/tests/test_application.py", "python/tests/test_application_session.py"]
    support = ["integration/contracts/fixtures/python/reflection_fixture.py",
               "integration/contracts/fixtures/foundation/native_reflection.py",
               "integration/contracts/fixtures/foundation/effect_ledger.py"]
    def fixtures():
        return [{"path": path, "sha256": hashlib.sha256((bridge / path).read_bytes()).hexdigest()}
                for path in files + support]
    before = sources()
    original_fixtures = fixtures()
    inventory, cases = [], unittest.TestSuite()
    for index, relative in enumerate(files):
        source = bridge / relative
        spec = importlib.util.spec_from_file_location(f"foundation_suite_{index}", source)
        module = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = module
        spec.loader.exec_module(module)
        selected = unittest.defaultTestLoader.loadTestsFromModule(module)
        if selected.countTestCases() == 0:
            raise RuntimeError("empty required semantic source suite")
        inventory.append({"path": relative, "sha256": hashlib.sha256(source.read_bytes()).hexdigest(),
                          "tests": selected.countTestCases()})
        cases.addTests(selected)
    result = unittest.TextTestRunner(verbosity=2, resultclass=Result).run(cases)
    unchanged = sources() == before and fixtures() == original_fixtures
    valid = (result.wasSuccessful() and not result.skipped and len(result.observed) == result.testsRun
             and all(test["state"] == "passed" for test in result.observed) and unchanged)
    record = {"schema": "snakebridge.foundation.python/1", "python": sys.version,
              "state": "executed_passed" if valid else "executed_failed", "files": inventory,
              "tests": result.observed, "test_count": result.testsRun,
              "failures": len(result.failures) + len(result.errors), "skipped": len(result.skipped),
              "source_inventory": before, "source_unchanged": unchanged,
              "fixture_inventory": original_fixtures,
              "source_sha256": hashlib.sha256(json.dumps(before, sort_keys=True, separators=(",", ":")).encode()).hexdigest(),
              "python_executable": str(Path(sys.executable).resolve()),
              "python_executable_sha256": hashlib.sha256(Path(sys.executable).read_bytes()).hexdigest()}
    with Path(options.output).open("x", encoding="utf8") as stream:
        json.dump(record, stream, sort_keys=True, separators=(",", ":"))
    return 0 if valid else 1


if __name__ == "__main__":
    raise SystemExit(main())
