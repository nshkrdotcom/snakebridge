"""B1. Exercise the public build entry on both live frontends in one fresh tree."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def run(tool, *args):
    return subprocess.run([shutil.which(tool) or tool, *args], cwd=ROOT, check=True,
                          stdout=subprocess.PIPE, encoding="utf-8", timeout=120).stdout


class Acquisition(unittest.TestCase):
    def test_review_then_emit(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            crate = ROOT / "fixtures/hex_facade"
            target = "x86_64-pc-windows-msvc" if os.name == "nt" else "x86_64-unknown-linux-gnu"
            graph = run("rustup", "run", "1.98.0-" + target, "cargo", "metadata",
                        "--manifest-path", crate / "Cargo.toml", "--format-version", "1",
                        "--filter-platform", target, "--frozen")
            (work / "graph.json").write_text(graph, encoding="utf-8")
            observer = "snakebridge-rust-observer" + (".exe" if os.name == "nt" else "")
            manifest = work / "inputs.json"
            manifest.write_text(json.dumps([
                dict(language="python", module="Live.Math", package="math",
                     executable=sys.executable, runtime_observation=True, preferred=[["math", "isqrt"]]),
                dict(language="rust", module="Live.Hex", cargo_metadata="graph.json",
                     executable=str(ROOT / "stage" / observer), target=target, toolchain="1.98.0",
                     package_id=json.loads(graph)["resolve"]["root"], lockfile=str(crate / "Cargo.lock"),
                     preferred=["hex_facade::decode"])
            ]), encoding="utf-8")
            review = json.loads(run("mix", "snakebridge.bind", manifest, "--plan").splitlines()[-1])
            output = work / "generated"
            run("mix", "snakebridge.bind", manifest, output, "--expect-plan", review["id"])
            inventory = json.loads((output / "inventory.json").read_text(encoding="utf-8"))
            exports = [(lib["module"], entry["name"]) for lib in inventory["libraries"]
                       for entry in lib["entries"] if entry["status"] == "selected"]
            self.assertCountEqual(exports, [("Live.Hex", "decode"), ("Live.Math", "isqrt")])
            for lib in inventory["libraries"]:
                self.assertEqual(lib["plan_id"], review["id"])


if __name__ == "__main__":
    unittest.main()
