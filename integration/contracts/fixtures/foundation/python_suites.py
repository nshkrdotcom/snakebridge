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

    def addSuccess(self, test):
        super().addSuccess(test)
        self.observed.append({"id": test.id(), "state": "passed"})

    def addFailure(self, test, error):
        super().addFailure(test, error)
        self.observed.append({"id": test.id(), "state": "failed"})

    def addError(self, test, error):
        super().addError(test, error)
        self.observed.append({"id": test.id(), "state": "error"})

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        self.observed.append({"id": test.id(), "state": "skipped"})


def source_inventory(root):
    paths = sorted(root.rglob("*.py"))
    if not paths or any(path.is_symlink() for path in paths):
        raise RuntimeError("missing or linked SDK source")
    return [{"path": path.relative_to(root).as_posix(),
             "sha256": hashlib.sha256(path.read_bytes()).hexdigest()} for path in paths]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bridge", required=True)
    parser.add_argument("--pit", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--suite", choices=("guest", "observer"), default="guest")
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
    source_roots = {"snakebridge_guest": roots[0], "snakepit_guest": roots[1]}
    fixtures = ["integration/contracts/fixtures/python/reflection_fixture.py",
                "integration/contracts/fixtures/foundation/native_reflection.py"]
    fixture_sources = [{"path": path, "sha256": hashlib.sha256((bridge / path).read_bytes()).hexdigest()}
                       for path in fixtures]
    files = ["core/snakebridge_runtime/test/python/test_guest.py",
             "core/snakebridge_runtime/test/python/test_linked_contract.py",
             "python/tests/test_linked.py", "python/tests/test_foundation.py",
             "python/tests/test_application.py", "python/tests/test_application_protocol.py",
             "python/tests/test_reflection_protocol.py"]
    if options.suite == "observer":
        source_roots = {"snakebridge_observe": bridge / "tools/snakebridge_observer/priv/python"}
        files = ["tools/snakebridge_observer/test/python/" + name for name in
                 ("test_etf.py", "test_observer.py", "test_reviewed_observer.py", "test_static_analysis.py", "test_installation.py")]
        fixture_sources = []
    sources = {name: source_inventory(path) for name, path in source_roots.items()}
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
    valid = result.wasSuccessful() and not result.skipped and len(result.observed) == result.testsRun
    unchanged = sources == {name: source_inventory(path) for name, path in source_roots.items()}
    unchanged = unchanged and all(item["sha256"] == hashlib.sha256((bridge / item["path"]).read_bytes()).hexdigest()
                                  for item in inventory + fixture_sources)
    valid = valid and unchanged
    record = {"schema": "snakebridge.foundation.python/1" if options.suite == "guest" else "snakebridge.foundation.observer-python/1", "python": sys.version,
              "state": "executed_passed" if valid else "executed_failed", "files": inventory,
              "sdk_sources": sources, "fixture_sources": fixture_sources, "sources_unchanged": unchanged,
              "tests": result.observed, "test_count": result.testsRun,
              "failures": len(result.failures) + len(result.errors), "skipped": len(result.skipped)}
    with Path(options.output).open("x", encoding="utf8") as stream:
        json.dump(record, stream, sort_keys=True, separators=(",", ":"))
    return 0 if valid else 1


if __name__ == "__main__":
    raise SystemExit(main())
