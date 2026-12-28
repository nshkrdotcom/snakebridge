import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import venv

ROOT = Path(__file__).resolve().parents[4]
SCRIPT = ROOT / "tools/snakebridge_observer/priv/python/installation.py"
SPEC = importlib.util.spec_from_file_location("installation", SCRIPT)
INSTALLATION = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(INSTALLATION)


class InstallationTest(unittest.TestCase):
    def test_home_spacing_and_ambiguity(self):
        absolute = str(Path(sys.executable).parent)
        self.assertEqual(str(INSTALLATION.home("home\t= " + absolute + "\r\n")), absolute)
        for text in ("home=relative\n", "home=\n", "", "home=" + absolute + "\nhome=" + absolute):
            with self.assertRaises(ValueError):
                INSTALLATION.home(text)

    def test_prepared_environment_binds_actual_sdk_roots_and_config(self):
        with tempfile.TemporaryDirectory() as temp:
            target = Path(temp) / "environment"
            venv.EnvBuilder(with_pip=False).create(target)
            executable = target / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
            site = subprocess.check_output([str(executable), "-I", "-c", "import sysconfig;print(sysconfig.get_path('purelib'))"], text=True).strip()
            for name, source in (("snakebridge_guest", ROOT / "python/src/snakebridge_guest"),
                                 ("snakepit_guest", ROOT.parent / "snakepit/python/src/snakepit_guest")):
                shutil.copytree(source, Path(site) / name, ignore=shutil.ignore_patterns("__pycache__"))
            env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
            result = subprocess.run([str(executable), "-I", str(SCRIPT), str(executable)], env=env,
                                    text=True, capture_output=True, check=True)
            value = json.loads(result.stdout)
            self.assertEqual(value["launcher"], executable.as_posix())
            self.assertEqual(value["pyvenv_cfg"]["path"], (target / "pyvenv.cfg").as_posix())
            self.assertEqual(target / value["environment"]["site"], Path(site))
            for name in ("snakebridge_guest", "snakepit_guest"):
                self.assertIn(name + "/__init__.py", value["environment"]["files"])
            (target / "pyvenv.cfg").write_text("home=relative\n", encoding="utf-8")
            bad = subprocess.run([str(executable), "-I", str(SCRIPT), str(executable)], env=env, capture_output=True)
            self.assertNotEqual(bad.returncode, 0)


if __name__ == "__main__":
    unittest.main()
