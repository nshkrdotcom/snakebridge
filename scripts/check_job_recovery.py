"""Run against a compiled native or detached consumer with MIX_ENV=test on Linux."""
import argparse
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from uuid import uuid4


def wait(check):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(.05)
    raise AssertionError("recovery checkpoint timed out")


def qualify(project, root, dspex):
    env = dict(os.environ, MIX_ENV="test", ERL_FLAGS="+S 2:2")
    unit = "snake-job-test-" + uuid4().hex
    database = root / "jobs.sqlite3"
    effect = root / "effects"
    release = root / "release"
    (root / "fixture.py").write_text("""
import os
from pathlib import Path
import time

def record(directory, label):
    root = Path(directory)
    with (root / 'effects').open('a') as stream:
        stream.write(label + '\\n')
        stream.flush()
        os.fsync(stream.fileno())
    while not (root / 'release').exists():
        time.sleep(.05)
    return "x" * 400_000 if label == "storage" else 42

def predict():
    import dspy
    from dspy.utils import DummyLM
    with dspy.context(lm=DummyLM([{"answer": "four"}])):
        return dspy.Predict("question -> answer")(question="Two plus two?").answer
""")

    # Use each selected application's installed priv; in a welded product the
    # semantic guest shares snakebridge's priv directory with the channel.
    def beam(code, *, background=False):
        command = ["mix", "run", "--no-compile", "-e", code, "--", str(root)]
        if background:
            return subprocess.Popen(command, cwd=project, env=env)
        return subprocess.check_output(command, cwd=project, env=env, text=True)

    prelude = "[dir] = System.argv(); {:ok,s} = Snakepit.Jobs.open(dir); "
    paths = beam(prelude + """
    app = if :code.lib_dir(:snakebridge_runtime) == {:error,:bad_name}, do: :snakebridge, else: :snakebridge_runtime
    IO.puts("GUEST_PATH=" <> Enum.map_join([app,:snakebridge], ":", fn a ->
      Path.join(to_string(:code.priv_dir(a)), "python") end))
    """).split("GUEST_PATH=")[-1].strip()
    pythonpath = paths + os.pathsep + str(root)

    def submit(key):
        return f'SnakeBridge.submit(s,"{key}","fixture-A","fixture","record",[dir,"{key}"],%{{}},60_000)'

    def state(key):
        with sqlite3.connect(database) as db:
            row = db.execute("SELECT state FROM jobs_v2 WHERE submission_key=?", (key,)).fetchone()
            return row and row[0]

    guest = [sys.executable, "-m", "snakebridge_channel.jobs", str(root), "--release-id", "fixture-A"]
    subprocess.run(["systemd-run", "--user", "--collect", "--unit", unit,
                    "--property=KillMode=control-group", "--property=Restart=on-failure",
                    "--property=LimitFSIZE=131072", "--setenv=LITELLM_LOCAL_MODEL_COST_MAP=True",
                    "--setenv=PYTHONPATH=" + pythonpath, *guest], check=True)
    controller = None
    try:
        controller = beam(prelude + '{:ok,id} = ' + submit("first") +
                          '; File.write!(Path.join(dir,"id"),id); Process.sleep(:infinity)', background=True)
        wait(lambda: effect.exists() and "first" in effect.read_text())
        controller.kill()
        controller.wait(10)
        assert controller.returncode == -signal.SIGKILL
        # A rival owner cannot mark the live attempt unknown.
        rival = subprocess.run(guest, env=dict(os.environ, PYTHONPATH=pythonpath),
                               capture_output=True, timeout=5)
        assert rival.returncode != 0 and state("first") == "running"
        release.touch()
        wait(lambda: state("first") == "completed")
        beam(prelude + 'id=File.read!(Path.join(dir,"id")); {:ok,42}=Snakepit.result(s,id); '
             + '{:ok,^id}=' + submit("first") +
             '; {:error,:submission_conflict}=SnakeBridge.submit(s,"first","fixture-A","math","sqrt",[4],%{},60_000)')
        release.unlink()
        beam(prelude + '{:ok,id}=' + submit("second") + '; File.write!(Path.join(dir,"second"),id)')
        wait(lambda: "second" in effect.read_text())
        beam(prelude + 'id=File.read!(Path.join(dir,"second")); {:ok,"cancel_requested"}=Snakepit.cancel(s,id); '
             + '{:ok,queued}=' + submit("queued") + '; {:ok,"cancelled"}=Snakepit.cancel(s,queued)')
        subprocess.run(["systemctl", "--user", "kill", "--signal=KILL", unit], check=True)
        wait(lambda: state("second") == "unknown")
        assert state("queued") == "cancelled"
        assert effect.read_text().splitlines() == ["first", "second"]
        # Constrain the service process alone. This forces a real filesystem
        # write failure after the Python effect, without filling the host disk.
        release.touch()
        beam(prelude + '{:ok,_}=' + submit("storage"))
        wait(lambda: state("storage") == "unknown")
        assert effect.read_text().splitlines().count("storage") == 1
        beam(prelude + '{:ok,_}=SnakeBridge.submit(s,"deadline","fixture-A","time","sleep",[30],%{},1500)')
        wait(lambda: state("deadline") == "unknown")
        if dspex:
            beam(prelude + '{:ok,id}=SnakeBridge.submit(s,"predict","fixture-A","fixture","predict",[],%{},60_000); '
                 + 'File.write!(Path.join(dir,"prediction"),id)')
            wait(lambda: state("predict") in ("completed", "failed", "unknown"))
            beam(prelude + 'id=File.read!(Path.join(dir,"prediction")); {:ok,"four"}=Snakepit.result(s,id)')
            print("Passed copied prediction with the DSPex f82e937 dependency dspy==3.5.0.")
        print("Passed result-write failure and hard deadline recovery.")
        print("Passed host SIGKILL, disconnected completion, deduplication, rival ownership, "
              "queued/running cancellation and guest SIGKILL without duplicate effects.")
    finally:
        if controller and controller.poll() is None:
            controller.kill()
            controller.wait()
        subprocess.run(["systemctl", "--user", "stop", unit], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("--dspex", action="store_true", help="exercise the migrated dspy==3.5.0 workflow")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        qualify(args.project.resolve(), Path(directory), args.dspex)
