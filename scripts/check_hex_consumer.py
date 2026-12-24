"""Build and consume signed local source candidates. Never contacts a publisher."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
import argparse
import hashlib
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile

bridge = Path(__file__).resolve().parents[1]
pit, sub = (bridge.parent / name for name in ("snakepit", "sub"))
examples = bridge / "examples"
windows = os.name == "nt"
mix, elixir = (shutil.which(name + (".bat" if windows else "")) for name in ("mix", "elixir"))
projects = [sub / "core/sub_core", sub / "apps/sub", sub / "apps/sub_ind",
            pit / "core/snakepit_core", pit / "core/snakepit", pit / "core/snakepit_pool",
            pit / "core/snakepit_runtime", pit / "extensions/snakepit_sub",
            pit / "extensions/snakepit_sub_ind", bridge / "core/snakebridge_runtime",
            bridge / "apps/snakebridge"]
base = {"snakepit_core", "snakebridge_runtime"}
pinned = base | {"snakepit", "snakebridge", "sub_core"}
direct = {"snakepit_sub", "sub"}
independent = {"snakepit_sub_ind", "sub_ind"}
external = {"boundary", "telemetry"}


def run(env, cwd, *cmd):
    subprocess.run(cmd, cwd=cwd, check=True, env=env)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(env, root, public, cache):
    archives = public / "tarballs"
    archives.mkdir(parents=True)
    for path in projects:
        dest = root / path.name
        files = subprocess.check_output(["git", "ls-files", "-z", "--", "lib", "priv", "build"], cwd=path, env=env)
        for name in filter(None, files.decode().split("\0")):
            (dest / name).parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(path / name, dest / name)
        license_dir = path if (path / "LICENSE").exists() else path.parents[1]
        shutil.copyfile(license_dir / "LICENSE", dest / "LICENSE")
        if path.parent == sub / "apps":
            run(env, root, sys.executable, sub / "scripts/source_bundle.py", path.name, dest)
    run(env, root, elixir, bridge / "scripts/candidates.exs", root, *projects)
    for path in projects:
        stage = root / path.name
        run(env, stage, mix, "hex.build")
        archive, = stage.glob("*.tar")
        shutil.move(archive, archives / archive.name)
    for name in ("boundary-0.12.1.tar", "telemetry-1.4.3.tar"):
        pinned = (sub / "apps/sub/mix.lock").read_text()
        if digest(cache / name) not in pinned:
            raise ValueError("external archive does not match the Sub lock")
        shutil.copyfile(cache / name, archives / name)
    run(env, root, mix, "hex.registry", "build", "public", "--name", "hexpm", "--private-key", root / "key.pem")
    return archives


def verify(env, host, archives, expected):
    run(env, host, mix, "deps.get")
    installed = {p.name for p in (host / "deps").iterdir()}
    if installed != expected:
        raise ValueError(("dependency mismatch", installed ^ expected))
    for name in installed:
        archive, = archives.glob(name + "-*.tar")
        fetched = host.parent / "hex/packages/hexpm" / archive.name
        if digest(archive) != digest(fetched):
            raise ValueError(f"unexpected archive for {name}")
        print(archive.name, digest(fetched), flush=True)


def qualify(env, host, archives, providers, fixture):
    host.mkdir()
    roots = ["snakebridge_runtime"] if not providers else ["snakebridge"]
    roots.extend(sorted(name for name in providers if name.startswith("snakepit")))
    deps = ", ".join('{:' + app + ', ">= 0.0.0"}' for app in roots)
    (host / "mix.exs").write_text(f"""
defmodule Detached.MixProject do
  use Mix.Project
  def project, do: [app: :markdown_examples, version: "1.0.0", deps: [{deps}]]
end
""")
    if not providers:
        shutil.copytree(examples / "generated/lib", host / "lib")
        verify(env, host, archives, base)
        run(env, host, mix, "compile", "--warnings-as-errors")
        run(env, host, mix, "run", "--no-compile", "-e", """
defmodule Injected do
  def invoke(_, request, _) do
    send(self(), :invoked)
    %{Snakepit.Core.Outcome.completed(request, request.operation.input) | result_validity: :valid}
  end
end
target = %Snakepit.Core.Target{authority_id: "fixture", selector: {:worker, "owned"}}
{:ok, ctx} = SnakeBridge.Context.new(target, executor: Injected)
for api <- [PythonMarkdown, RustMarkdown] do
  {:ok, "sample"} = api.render(ctx, "sample")
  receive do :invoked -> :ok after 0 -> raise "missing execution" end
  receive do :invoked -> raise "repeated execution" after 0 -> :ok end
end
""")
        print("generated runtime passed", sorted(base), flush=True)
        return
    expected = pinned | providers
    verify(env, host, archives, expected | external)
    shutil.copytree(examples / "generated/lib", host / "lib")
    if "snakepit_pool" in providers:
        shutil.copyfile(bridge / "scripts/pooled_consumer.ex", host / "lib/pooled_consumer.ex")
        exercise = "PooledConsumer.verify()"
    else:
        shutil.copyfile(examples / "render.ex", host / "lib/render.ex")
        samples = "python both rust both" if direct | independent == providers else "python basic rust basic"
        exercise = f"Render.main(~w({samples}), :stdio)"
    if "sub_ind" in providers:
        shutil.copyfile(examples / "custody.exs", host / "lib/custody.ex")
        shutil.copytree(examples / "config", host / "config")
        # A namespace is bound to its exact signed guardian. A second
        # installation must never adopt or reset another product's state.
        records = host.parent / (host.name[0] + "-ns")
        namespace = records / secrets.token_hex(16)
        for directory in (records, namespace):
            run(env, host, fixture, "private-dir", directory)
        config = host / "local.json"
        config.write_text(json.dumps(dict(route="local", records=str(records), namespace=str(namespace))))
        env["MARKDOWN_CUSTODY"] = str(config)
    for language in ("python", "rust"):
        releases = examples / "generated/releases"
        pin = language + ".pin"
        target = (releases / pin).read_text()
        shutil.copytree(releases / target, host / "generated/releases" / target)
        binding_dir = host / "generated/releases/bindings"
        binding_dir.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(releases / "bindings" / (target + ".json"), binding_dir / (target + ".json"))
        shutil.copyfile(releases / pin, host / "generated/releases" / pin)
    apps = " ".join(sorted(expected))
    (host / "lib/detached.ex").write_text(f"""
defmodule Detached do
  def verify do
    {{:ok, _}} = Application.ensure_all_started(:markdown_examples)
    modules = Enum.flat_map(~w({apps})a, &Application.spec(&1, :modules))
    true = Enum.uniq(modules) == modules
    {exercise}
  end
end
""")
    run(env, host, mix, "compile", "--warnings-as-errors")
    release = host / "release"
    run(env, host, mix, "release", "--path", release)
    libs = release / "lib"
    apps = {p.name.split("-")[0] for p in libs.iterdir()}
    if {a for a in apps if a.startswith(("sub", "snake"))} != expected:
        raise ValueError(("release mismatch", apps))
    if apps & {"boundary", "grpc", "exqlite", "mint", "mix", "ssl"}:
        raise ValueError(("unexpected application", apps))
    helpers = [p.name.split("-")[0] for p in libs.glob("*/priv/native/*")]
    wanted = {"subd" if p == "sub" else "subd_ind" for p in providers if p.startswith("sub")}
    if sorted(helpers) != sorted(wanted):
        raise ValueError(("helper mismatch", helpers, wanted))
    for binary in libs.glob("*/priv/native/*"):
        print(binary.name, digest(binary), flush=True)
    launcher = release / "bin" / ("markdown_examples.bat" if windows else "markdown_examples")
    runtime = {k: v for k, v in env.items() if not k.upper().startswith(
        ("SUB_", "MIX_", "HEX_", "CARGO_", "RUST", "ELIXIR_", "RELEASE_"))}
    subprocess.run([launcher, "eval", "Detached.verify()"], env=runtime, cwd=host, check=True, timeout=90)
    print(host.name, "passed", sorted(expected), flush=True)


def await_retention(env, root):
    # Cleanup proof covers the guest. A retained Independent guardian still
    # owns its namespace until its terminal retention deadline.
    if windows:
        run(env, root, "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", """
          $ErrorActionPreference = 'Stop'
          $prefix = (Get-Location).Path + '\\'
          $deadline = [DateTime]::UtcNow.AddSeconds(70)
          foreach ($p in Get-Process -Name 'subd_ind-*' -ErrorAction SilentlyContinue) {
            if ($p.Path -and $p.Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
              $ms = [int]($deadline - [DateTime]::UtcNow).TotalMilliseconds
              if ($ms -lt 0 -or !$p.WaitForExit($ms)) { throw 'guardian retention exceeded' }
            }
          }
          exit 0
        """)
    else:
        import select
        import time
        with select.epoll() as events:
            pending = set()
            try:
                for exe in Path("/proc").glob("[0-9]*/exe"):
                    try:
                        fd = os.pidfd_open(int(exe.parent.name))
                    except ProcessLookupError:
                        continue
                    try:
                        program = exe.readlink()
                        if program.is_relative_to(root) and program.name.startswith("subd_ind-"):
                            events.register(fd, select.EPOLLIN)
                            pending.add(fd)
                    except (PermissionError, FileNotFoundError):
                        pass
                    finally:
                        if fd not in pending:
                            os.close(fd)
                deadline = time.monotonic() + 70
                while pending:
                    ready = events.poll(max(0, deadline - time.monotonic()))
                    if not ready:
                        raise TimeoutError("guardian retention exceeded")
                    for fd, _ in ready:
                        events.unregister(fd)
                        pending.remove(fd)
                        os.close(fd)
            finally:
                for fd in pending:
                    os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    export = modes.add_parser("export", help="build one public signed snapshot without a listener")
    export.add_argument("directory", type=Path)
    consume = modes.add_parser("consume", help="qualify using a trusted snapshot over loopback")
    consume.add_argument("directory", type=Path)
    consume.add_argument("fixture", type=Path)
    consume.add_argument("--key-sha256", required=True,
                         help="trusted fingerprint of the snapshot public_key file")
    args = parser.parse_args()
    cache = Path(os.environ.get("HEX_HOME", Path.home() / ".hex")) / "packages/hexpm"
    env = os.environ.copy()
    for key in list(env):
        if key.startswith(("HEX_", "MIX_")) or key in ("ERL_LIBS", "MARKDOWN_CUSTODY"):
            del env[key]
    with tempfile.TemporaryDirectory(prefix="hex-") as directory:
        root = Path(directory)
        public = root / "public"
        env.update(HEX_HOME=str(root / "hex"), MIX_ENV="prod",
                   NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
        # Detached BEAM outputs and a fresh Hex cache are the isolation witness.
        # Reuse the checkout Cargo cache for dependencies, not a temporary target.
        env.setdefault("CARGO_TARGET_DIR", str(sub / "native/target"))
        if env.get("SUB_DEV_SIGNING"):
            env["SUB_DEV_CACHE_ROOT"] = str(Path(env["CARGO_TARGET_DIR"]).parent)
        if args.mode == "export":
            if args.directory.exists():
                raise FileExistsError(args.directory)
            env["HEX_OFFLINE"] = "1"
            try:
                build(env, root, public, cache)
            finally:
                (root / "key.pem").unlink(missing_ok=True)
            print("registry key sha256", digest(public / "public_key"), flush=True)
            shutil.copytree(public, args.directory)
            return

        fixture = args.fixture.resolve(strict=True)
        shutil.copytree(args.directory, public)
        archives = public / "tarballs"
        if digest(public / "public_key") != args.key_sha256:
            raise ValueError("untrusted registry key")
        print("registry key sha256", digest(public / "public_key"), flush=True)
        handler = partial(SimpleHTTPRequestHandler, directory=str(public))
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                url = f"http://127.0.0.1:{server.server_port}"
                run(env, root, mix, "hex.repo", "set", "hexpm", "--url", url,
                    "--public-key", public / "public_key")
                for mode, providers in [("runtime", set()), ("prod", direct),
                                        ("independent", independent), ("both", direct | independent),
                                        ("pooled", independent | {"snakepit_pool", "snakepit_runtime"})]:
                    profile = {"runtime": "prod", "pooled": "independent"}.get(mode, mode)
                    qualify(dict(env, MIX_ENV=profile), root / mode, archives, providers, fixture)
            finally:
                server.shutdown()
                await_retention(env, root)


if __name__ == "__main__":
    main()
