"""Fixed actual authoring/ownership source suites; no package or blind claim."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import unittest


FILES = (
    "tools/snakebridge_observer/test/python/test_observer.py",
    "tools/snakebridge_observer/test/python/test_reviewed_observer.py",
    "tools/snakebridge_observer/test/python/test_etf.py",
    "tools/snakebridge_observer/test/python/test_native_owner.py",
    "tools/snakebridge_observer/test/python/test_native_scope_cli.py",
    "integration/contracts/test/development_prepare_test.py",
    "integration/contracts/test/capture_command_test.py",
)
AUTHORING = (
    "tools/snakebridge_observer/test/python/test_static_analysis.py",
    "tools/snakebridge_observer/test/python/test_installation.py",
)


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--bridge", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--selection", choices=("full", "core"), default="full")
    flags = [value.partition("=")[0] for value in sys.argv[1:] if value.startswith("--")]
    if len(flags) != len(set(flags)):
        parser.error("duplicate singleton option")
    args = parser.parse_args()
    if sys.version_info[:2] != (3, 13):
        raise RuntimeError("actual Python3.13 required")
    root, output = Path(args.bridge).absolute(), Path(args.output).absolute()
    if output.exists() or not output.parent.is_dir():
        raise ValueError("fresh retained output required")
    runner = load("foundation_python_result", root / "integration/contracts/fixtures/foundation/python_suites.py")
    selected_files = FILES + AUTHORING if args.selection == "full" else FILES
    def inventory():
        paths = set(root / path for path in selected_files)
        for directory in ("tools/snakebridge_observer/priv/python", "tools/snakebridge_observer/priv/commands",
                          "integration/contracts/qualification/development", "integration/contracts/fixtures/development",
                          "integration/contracts/fixtures/foundation"):
            paths.update((root / directory).rglob("*.py"))
        return [{"path": path.relative_to(root).as_posix(), "bytes": path.stat().st_size,
                 "sha256": hashlib.sha256(path.read_bytes()).hexdigest()} for path in sorted(paths)]
    before = inventory()
    suite, files = unittest.TestSuite(), []
    for index, relative in enumerate(selected_files):
        selected = unittest.defaultTestLoader.loadTestsFromModule(load(f"foundation_tools_{index}", root / relative))
        if selected.countTestCases() == 0:
            raise RuntimeError("empty original authoring suite")
        files.append(dict(path=relative, tests=selected.countTestCases(),
                          sha256=hashlib.sha256((root / relative).read_bytes()).hexdigest()))
        suite.addTests(selected)
    result = unittest.TextTestRunner(verbosity=2, resultclass=runner.Result, failfast=True).run(suite)
    unchanged = before == inventory()
    valid = (result.wasSuccessful() and not result.skipped and unchanged and
             len(result.observed) == result.testsRun == sum(item["tests"] for item in files) and
             all(item["state"] == "passed" for item in result.observed))
    record = dict(schema="snakebridge.foundation.python-tools/1", python=sys.version, selection=args.selection,
        state="executed_passed" if valid else "executed_failed", files=files,
        tests=result.observed, test_count=result.testsRun, failures=len(result.failures) + len(result.errors),
        skipped=len(result.skipped), source_unchanged=unchanged, source_inventory=before,
        source_sha256=hashlib.sha256(json.dumps(before, sort_keys=True, separators=(",", ":")).encode()).hexdigest(),
        python_executable=str(Path(sys.executable).absolute()),
        python_executable_sha256=hashlib.sha256(Path(sys.executable).read_bytes()).hexdigest())
    with output.open("x", encoding="utf-8") as stream:
        json.dump(record, stream, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return 0 if valid else 1


if __name__ == "__main__":
    raise SystemExit(main())
