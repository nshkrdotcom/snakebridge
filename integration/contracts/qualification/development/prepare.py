"""Finite native preparation and manifest assembly for development FFI only.

No downloads, installs, generated positive answers, or blind qualification. Both
hosts produce independent actual oracle receipts. Assembly preserves the native
host paths and only joins receipts for the exact same catalog/source/archive.
"""
from __future__ import annotations

import argparse
import asyncio
import copy
import email.parser
import gzip
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import re
import secrets
import stat
import struct
import sys
import tomllib
import zipfile

HERE = Path(__file__).absolute().parent
CONTRACTS = HERE.parent.parent
FIXTURES = CONTRACTS / "fixtures/development"
ROLES = ("selection_only", "declared", "negative")
PACKAGE_GRAPHS = ("neutral", "runtime-only", "direct", "independent", "both-providers",
                  "pooled-independent", "remote-only", "external-service", "authoring",
                  "cargo-local", "cargo-tls", "python-wheel", "python-sdist")
LIMITS = {"frame_bytes": 8388608, "wire_nodes": 131072, "wire_depth": 112,
          "metadata_field_bytes": 1048576, "metadata_total_bytes": 2097152,
          "value_nodes": 10000, "value_bytes": 1048576, "value_depth": 32,
          "argument_slots": 64, "payload_handles": 64, "live_handles": 32,
          "scopes": 1, "release_batch_handles": 32}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def no_duplicates(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def data(path):
    return json.loads(read(path, 4194304), object_pairs_hook=no_duplicates)


def read(path, limit=536870912):
    path = route(path)
    info = path.stat()
    require(stat.S_ISREG(info.st_mode) and info.st_size <= limit, "nonregular or oversized input")
    with path.open("rb") as stream:
        value = stream.read(limit + 1)
    require(len(value) == info.st_size, "input changed or exceeded limit")
    return value


def route(path, *, missing=False):
    """Check the whole native route before any read, launch or first mutation."""
    path = Path(path)
    require(path.is_absolute() and ".." not in path.parts and
            os.path.normpath(str(path)) == str(path), "canonical absolute path required")
    for part in [path, *path.parents]:
        try:
            info = part.lstat()
        except FileNotFoundError:
            require(missing, "missing input route")
            continue
        require(not stat.S_ISLNK(info.st_mode) and not getattr(info, "st_file_attributes", 0) & 1024,
                "linked or reparse route")
        if part != path:
            require(stat.S_ISDIR(info.st_mode), "nondirectory ancestor")
    return path


def fresh_output(path):
    path = route(path, missing=True)
    require(not path.exists(), "fresh absolute output required")
    repository = route(CONTRACTS.parent.parent)
    require(not path.is_relative_to(repository), "output must be outside repository")
    return path


def digest(value):
    return hashlib.sha256(value).hexdigest()


def commitment(path):
    return {"path": str(path), "sha256": digest(read(path))}


def verify(record):
    require(set(record) == {"path", "sha256"}, "exact path/hash commitment required")
    require(digest(read(record["path"])) == record["sha256"], "input hash mismatch")
    return Path(record["path"])


def write(path, value):
    encoded = json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()
    require(len(encoded) <= 4194304, "oversized receipt")
    with route(path, missing=True).open("xb") as stream:
        stream.write(encoded)
        stream.flush()
        os.fsync(stream.fileno())


async def retain_owner(future):
    """Repeated caller cancellation cannot discard a pending acquired child."""
    while True:
        try:
            return await asyncio.shield(future)
        except asyncio.CancelledError:
            if future.done():
                return future.result()


async def command(argv, directory, log_prefix, timeout):
    require(0 < timeout <= 600 and len(argv) <= 128 and
            all(isinstance(arg, (str, Path)) and len(str(arg).encode()) <= 8192 and "\0" not in str(arg)
                for arg in argv), "bounded command")
    original_executable = commitment(Path(argv[0]))
    directory = route(directory)
    require(directory.is_dir(), "command directory required")
    log_prefix = route(log_prefix, missing=True)
    for suffix in (".stdout", ".stderr", ".json", ".acquisition-intent.json", ".acquisition-pending.json"):
        require(not route(log_prefix.with_suffix(suffix), missing=True).exists(), "fresh command outputs required")
    loop = asyncio.get_running_loop()
    started = loop.time()
    end = started + timeout
    attempt = secrets.token_hex(16)
    intent = {"schema": "snakebridge.ffi.command-acquisition/1", "phase": "intent", "attempt": attempt,
              "owner_pid": os.getpid(), "child_pid": None, "executable": original_executable,
              "original_end_monotonic_ms": int(end * 1000), "original_timeout_ms": round(timeout * 1000),
              "physical_completion": "unresolved", "descendant_cessation": "not_inferred"}
    # Native create may block the event loop. Record ownership before starting
    # it; neither timer delivery nor cancellation proves acquisition cessation.
    write(log_prefix.with_suffix(".acquisition-intent.json"), intent)
    child, tasks = None, []
    environment = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    creation = asyncio.create_task(asyncio.create_subprocess_exec(*map(str, argv), cwd=directory,
        env=environment, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE))
    async def drain(reader, path):
        count = 0
        with path.open("xb") as stream:
            while block := await reader.read(16384):
                count += len(block)
                require(count <= 16777216, "bounded tool output exceeded")
                stream.write(block)
            stream.flush()
            os.fsync(stream.fileno())
    status, reason = "failed", None
    try:
        # Acquisition is retained even if cancellation or the original end wins.
        # A late returned child is cleanup-only; it never receives a fresh end.
        child = await asyncio.wait_for(asyncio.shield(creation), max(0, end - loop.time()))
        tasks = [asyncio.create_task(drain(child.stdout, log_prefix.with_suffix(".stdout"))),
                 asyncio.create_task(drain(child.stderr, log_prefix.with_suffix(".stderr"))),
                 asyncio.create_task(child.wait())]
        remaining = end - loop.time()
        if remaining <= 0:
            raise TimeoutError("creation exhausted original command end")
        await asyncio.wait_for(asyncio.gather(*tasks), remaining)
        status = "passed" if child.returncode == 0 else "failed"
        reason = "exit"
    except BaseException as error:
        reason = type(error).__name__
    finally:
        if child is None:
            if not creation.done():
                pending = intent | {"phase": "pending"}
                try:
                    print(json.dumps(pending, sort_keys=True), file=sys.stderr, flush=True)
                    write(log_prefix.with_suffix(".acquisition-pending.json"), pending)
                except (OSError, ValueError):
                    # Pre-create intent persists even when later storage fails.
                    pass
            try:
                child = await retain_owner(creation)
            except BaseException as error:
                reason = reason or type(error).__name__
        if child is not None and child.returncode is None:
            try:
                child.kill()
            except (ProcessLookupError, OSError):
                pass
            try:
                completion = asyncio.create_task(asyncio.wait_for(child.wait(), 5))
                await retain_owner(completion)
            except (TimeoutError, asyncio.CancelledError, OSError):
                pass
        for task in tasks:
            if not task.done():
                task.cancel()
        await retain_owner(asyncio.gather(*tasks, return_exceptions=True))
    try:
        verify(original_executable)
    except (OSError, ValueError) as error:
        status, reason = "failed", "executable_changed:" + type(error).__name__
    receipt = {"argv": list(map(str, argv)), "cwd": str(directory), "status": status,
               "attempt": attempt, "owner_pid": os.getpid(),
               "acquisition_intent": commitment(log_prefix.with_suffix(".acquisition-intent.json")),
               "reason": reason, "exit_code": child.returncode if child else None, "pid": child.pid if child else None,
               "elapsed_ms": round((loop.time() - started) * 1000), "original_timeout_ms": round(timeout * 1000),
               "root_exit_observed": child is not None and child.returncode is not None,
               "descendant_cessation": "not_inferred", "executable": original_executable}
    print(json.dumps({key: receipt[key] for key in ("status", "reason", "pid", "root_exit_observed", "descendant_cessation")},
                     sort_keys=True), file=sys.stderr, flush=True)
    write(log_prefix.with_suffix(".json"), receipt)
    require(status == "passed", f"native command failed; retained {log_prefix}.json")
    return receipt


def package_metadata(path, language):
    """Read actual package identity/license without extracting or trusting names."""
    path = route(path)
    info = path.stat()
    require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= 536870912, "bounded package archive required")
    require(language in ("python", "rust"), "known package language required")
    with path.open("rb") as stream:
        magic = stream.read(4)
    if magic.startswith(b"PK"):
        selected = zip_metadata(path, language)
    else:
        selected = tar_metadata(path, language, magic)
    require(len(selected) == 1, "exact one authoritative package metadata record required")
    if language == "rust":
        package = tomllib.loads(selected[0].decode())["package"]
        result = {key: package[key] for key in ("name", "version", "license")}
        require(all(isinstance(value, str) and 0 < len(value.encode()) <= 256 for value in result.values()),
                "bounded package identity/license required")
        return result
    package = email.parser.BytesParser().parsebytes(selected[0])
    require(len(package.get_all("Name", [])) == len(package.get_all("Version", [])) == 1,
            "duplicate/missing package identity")
    require(len(package.get_all("License-Expression", [])) <= 1 and len(package.get_all("License", [])) <= 1,
            "duplicate package license")
    license_value = package.get("License-Expression") or package.get("License")
    require(isinstance(license_value, str) and 0 < len(license_value.encode()) <= 256, "explicit reviewed license required")
    return {"name": package["Name"], "version": package["Version"], "license": license_value}


class ArchiveInventory:
    def __init__(self, language):
        self.language = language
        self.count, self.total = 0, 0
        self.names, self.folded, self.components, self.kinds = set(), set(), {}, {}

    def accept(self, name, size, directory, mode):
        self.count += 1
        self.total += size
        require(self.count <= 100000 and self.total <= 536870912 and 0 <= size <= 67108864,
                "package entry/aggregate bounds")
        parts = PurePosixPath(name.rstrip("/")).parts
        require(parts and len(parts) <= 64 and len(name.encode()) <= 4096 and
                not any(ord(ch) < 32 for ch in name) and not name.startswith("/") and "\\" not in name and ":" not in name and
                all(part not in ("", ".", "..") for part in name.rstrip("/").split("/")), "unsafe package name")
        require(name not in self.names and name.casefold() not in self.folded,
                "duplicate or oversized package entry")
        self.names.add(name); self.folded.add(name.casefold())
        for index in range(1, len(parts) + 1):
            prefix = "/".join(parts[:index])
            previous = self.components.setdefault(prefix.casefold(), prefix)
            require(previous == prefix, "case-aliased package path component")
            is_directory = index < len(parts) or directory
            prior_kind = self.kinds.setdefault(prefix, is_directory)
            require(prior_kind == is_directory, "package file/directory collision")
        require(stat.S_IFMT(mode) in (0, stat.S_IFREG, stat.S_IFDIR), "archive special file")
        require(not directory or size == 0, "directory payload refused")
        selected = not directory and (self.language == "rust" and len(parts) == 2 and parts[-1] == "Cargo.toml" or
                                     self.language == "python" and len(parts) <= 2 and parts[-1] in ("PKG-INFO", "METADATA"))
        if selected:
            require(size <= 1048576, "oversized package metadata")
        return selected


def zip_metadata(path, language):
    # Admit the central directory before ZipFile can allocate its ZipInfo list.
    # Packages here have finite ordinary ZIP records; ZIP64/multipart/encryption
    # are explicit refusals, never a bypass of the source archive bounds.
    inventory, selected_names = ArchiveInventory(language), []
    with path.open("rb") as stream:
        size = path.stat().st_size
        tail_size = min(size, 65557)
        stream.seek(size - tail_size)
        tail = stream.read(tail_size)
        offset = tail.rfind(b"PK\x05\x06")
        require(offset >= 0 and len(tail) - offset >= 22, "ZIP end record missing")
        signature, disk, start_disk, disk_count, count, length, start, comment = struct.unpack_from("<4s4H2LH", tail, offset)
        require(offset + 22 + comment == len(tail) and disk == start_disk == 0 and disk_count == count and
                0 < count < 65535 and 0 < length <= 16777216 and start != 0xFFFFFFFF and
                start + length == size - tail_size + offset, "bounded single-disk non-ZIP64 directory required")
        stream.seek(start)
        consumed = 0
        for _ in range(count):
            fixed = stream.read(46)
            require(len(fixed) == 46 and fixed[:4] == b"PK\x01\x02", "ZIP directory record")
            fields = struct.unpack("<4s6H3L5H2L", fixed)
            flags, method, compressed, expanded = fields[3], fields[4], fields[8], fields[9]
            name_size, extra_size, comment_size, entry_disk = fields[10:14]
            mode, local_offset = fields[15] >> 16, fields[16]
            require(not flags & 1 and method in (0, 8) and entry_disk == 0 and
                    0 < name_size <= 4096 and compressed <= 67108864 and expanded <= 67108864 and
                    local_offset < start and consumed + 46 + name_size + extra_size + comment_size <= length,
                    "ZIP record bounds/format")
            encoded = stream.read(name_size)
            name = encoded.decode("utf-8" if flags & 2048 else "cp437")
            if inventory.accept(name, expanded, name.endswith("/"), mode):
                selected_names.append(name)
            stream.seek(extra_size + comment_size, 1)
            consumed += 46 + name_size + extra_size + comment_size
        require(consumed == length, "ZIP directory count/length differs")
    require(len(selected_names) == 1, "exact one package metadata record required")
    with zipfile.ZipFile(path) as archive:
        require(len(archive.infolist()) == count, "ZIP inventory changed")
        require(archive.testzip() is None, "package CRC")
        return [archive.read(selected_names[0])]


def tar_metadata(path, language, magic):
    # Stream bounded headers and payloads ourselves. TarFile.getmembers()/PAX
    # pre-parsing would allocate attacker-controlled metadata before admission.
    selected, inventory, local_pax, long_name = [], ArchiveInventory(language), {}, None
    raw = path.open("rb")
    stream = gzip.GzipFile(fileobj=raw) if magic[:2] == b"\x1f\x8b" else raw
    total, headers = 0, 0

    def take(size):
        nonlocal total
        require(0 <= size <= 1048576 and total + size <= 536870912, "bounded TAR read")
        value = stream.read(size)
        total += len(value)
        require(len(value) == size, "truncated TAR")
        return value

    def number(value):
        text = value.rstrip(b"\0 ").lstrip(b" ")
        require(not text or all(char in b"01234567" for char in text), "ordinary octal TAR number required")
        return int(text or b"0", 8)

    def pax(value):
        result, offset = {}, 0
        while offset < len(value):
            space = value.find(b" ", offset, min(len(value), offset + 16))
            require(space > offset and value[offset:space].isdigit(), "PAX record length")
            length = int(value[offset:space])
            require(space < offset + length <= len(value) and value[offset + length - 1] == 10, "PAX record bounds")
            key, sep, item = value[space + 1:offset + length - 1].partition(b"=")
            require(sep and key and len(key) <= 256, "PAX key/value")
            key, item = key.decode(), item.decode()
            require(key not in result and key != "linkpath" and not key.startswith(("GNU.sparse", "SCHILY")),
                    "duplicate/special PAX field")
            result[key] = item
            offset += length
        return result

    try:
        while True:
            block = take(512)
            if not any(block):
                require(not any(take(512)), "two TAR end blocks required")
                while tail := stream.read(65536):
                    total += len(tail)
                    require(total <= 536870912 and not any(tail), "TAR trailer bounds/content")
                require(not local_pax and long_name is None, "unconsumed extended TAR name")
                break
            headers += 1
            require(headers <= 100000, "TAR header count")
            require(number(block[148:156]) == sum(block[:148]) + 256 + sum(block[156:]), "TAR header checksum")
            size, mode = number(block[124:136]), number(block[100:108])
            require(size <= 67108864, "TAR entry size")
            kind = block[156:157]
            name = block[:100].split(b"\0", 1)[0].decode()
            prefix = block[345:500].split(b"\0", 1)[0].decode() if block[257:262] == b"ustar" else ""
            if prefix:
                name = prefix + "/" + name
            if kind in (b"x", b"g", b"L"):
                require(size <= 1048576, "extended TAR metadata bound")
                payload = take(size)
                take((-size) % 512)
                if kind == b"L":
                    require(long_name is None and size <= 4097, "bounded unique GNU long name")
                    long_name = payload.rstrip(b"\0").decode()
                else:
                    values = pax(payload)
                    if kind == b"g":
                        require(not {"path", "size"} & values.keys(), "global PAX path/size refused")
                        # No global field is consumed by this finite reader.
                        # Validate and discard it; repeated ignored headers may
                        # not accumulate unbounded retained metadata.
                    else:
                        require(not local_pax, "duplicate per-entry PAX header")
                        local_pax = values
                continue
            require(kind in (b"0", b"\0", b"5"), "TAR links/special entries refused")
            effective = local_pax
            name = effective.get("path", long_name or name)
            if "size" in effective:
                require(effective["size"].isascii() and effective["size"].isdigit() and len(effective["size"]) <= 10,
                        "PAX size syntax")
                size = int(effective["size"])
            local_pax, long_name = {}, None
            wanted = inventory.accept(name, size, kind == b"5", mode)
            remaining, pieces = size, []
            while remaining:
                chunk = take(min(65536, remaining))
                if wanted:
                    pieces.append(chunk)
                remaining -= len(chunk)
            take((-size) % 512)
            if wanted:
                selected.append(b"".join(pieces))
                require(len(selected) <= 1, "multiple package metadata records")
    finally:
        stream.close()
        if stream is not raw:
            raw.close()
    require(inventory.count > 0, "empty TAR")
    return selected


def native_host():
    require(sys.implementation.name == "cpython" and sys.version_info[:2] == (3, 13), "CPython 3.13 preparation required")
    host = {"Linux": "linux", "Windows": "windows"}.get(platform.system())
    arch = {"x86_64": "x86_64", "AMD64": "x86_64", "aarch64": "aarch64", "ARM64": "aarch64"}.get(platform.machine())
    if host == "linux":
        require("microsoft" not in platform.release().lower(), "WSL cannot fill a native Linux cell")
        with Path(sys.executable).open("rb") as stream:
            header = stream.read(64)
        require(header[:6] == b"\x7fELF\x02\x01", "actual 64-bit little-endian ELF interpreter required")
        machine, = struct.unpack_from("<H", header, 18)
        actual = {62: "x86_64", 183: "aarch64"}.get(machine)
        require(actual is not None and actual == arch == os.uname().machine,
                "interpreter/kernel machine differs; emulation cannot fill a native cell")
    if host == "windows":
        import ctypes
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.GetCurrentProcess.restype = ctypes.c_void_p
        kernel.IsWow64Process2.argtypes = (ctypes.c_void_p, ctypes.POINTER(ctypes.c_ushort), ctypes.POINTER(ctypes.c_ushort))
        kernel.IsWow64Process2.restype = ctypes.c_int
        process_machine, native_machine = ctypes.c_ushort(), ctypes.c_ushort()
        require(kernel.IsWow64Process2(kernel.GetCurrentProcess(), ctypes.byref(process_machine), ctypes.byref(native_machine)),
                "actual Windows process/native machine query failed")
        require(process_machine.value == 0, "emulated Windows process cannot fill a native cell")
        arch = {0x8664: "x86_64", 0xAA64: "aarch64"}.get(native_machine.value)
    require(host and arch and struct.calcsize("P") == 8, "actual supported native host required")
    return host, arch + ("-unknown-linux-gnu" if host == "linux" else "-pc-windows-msvc")


def complete_tree(root):
    """Same all-file rows as Manifest.complete_tree!, including bytecode/cache."""
    root = route(root)
    require(root.is_dir(), "private Python environment directory required")
    rows, folded = [], {}

    def walk(directory, relative, depth):
        require(depth <= 64 and len(rows) <= 100000, "environment depth/file bound")
        names = []
        with os.scandir(directory) as entries:
            for entry in entries:
                names.append(entry.name)
                require(len(names) <= 16384, "environment directory entry bound")
        for name in sorted(names):
            child = directory / name
            path = relative + "/" + name if relative else name
            require(folded.setdefault(path.casefold(), path) == path, "case-aliased environment path")
            info = child.lstat()
            require(not stat.S_ISLNK(info.st_mode) and not getattr(info, "st_file_attributes", 0) & 1024,
                    "linked/reparse environment entry")
            if stat.S_ISDIR(info.st_mode):
                walk(child, path, depth + 1)
            else:
                require(stat.S_ISREG(info.st_mode) and info.st_size <= 67108864, "bounded regular environment file")
                rows.append({"path": path, "bytes": info.st_size, "sha256": digest(read(child, 67108864))})
                require(len(rows) <= 100000, "environment file bound")
    walk(root, "", 0)
    return sorted(rows, key=lambda row: row["path"])


def verify_toolchain(pin, environment, host, target):
    record = data(verify(pin))
    require(set(record) == {"schema", "state", "host", "target", "host_id", "elixir", "otp", "tools",
                            "python_environment", "observer_environment", "rust_observer"}, "closed actual tool receipt required")
    require(record["schema"] == "snakebridge.ffi.tools/1" and record["state"] == "executed_passed" and
            record["host"] == host and record["target"] == target == environment["target"] and
            record["host_id"] == environment["host_id"] and record["elixir"] == "1.20.5" and record["otp"] == "29.1.2",
            "actual matching native tool receipt required")
    require(set(record["tools"]) == {"cargo", "elixir", "mix", "observer_python", "python", "rustc", "rustdoc"}, "exact tool inventory required")
    for name, tool in record["tools"].items():
        fields = {"executable", "sha256", "argv", "observation"}
        if name in ("python", "observer_python"):
            fields.add("image")
        require(set(tool) == fields, "closed tool observation required")
        require(tool["executable"] == environment[name] and tool["argv"] == ["--version"],
                "native tool route/canonical version invocation differs from its actual receipt")
        observation = tool["observation"]
        require(isinstance(observation, str) and 0 < len(observation.encode()) <= 65536,
                "bounded actual version observation required")
        expected = {"cargo": "cargo 1.98.0", "rustc": "rustc 1.98.0", "elixir": "Elixir 1.20.5",
                    "mix": "Mix 1.20.5", "python": "Python 3.13.", "observer_python": "Python 3.13.",
                    "rustdoc": "rustdoc 1.98.0"}[name]
        require(expected in observation, "recorded actual toolchain is not the selected qualification version")
        verify({"path": environment[name], "sha256": tool["sha256"]})
        if name in ("python", "observer_python"):
            launcher = route(environment[name])
            image = tool["image"]
            require(set(image) == {"path", "sha256", "pyvenv_cfg"}, "closed native Python image required")
            if os.name == "nt" and launcher.parent.name.lower() == "scripts":
                config = launcher.parent.parent / "pyvenv.cfg"
                raw = read(config, 65536)
                homes = re.findall(r"^[\t ]*home[\t ]*=[\t ]*([^\r\n]*)", raw.decode(), re.MULTILINE)
                sites = re.findall(r"^[\t ]*include-system-site-packages[\t ]*=[\t ]*([^\r\n]*)", raw.decode().lower(), re.MULTILINE)
                require(len(homes) == 1 and sites == ["false"], "private native Python environment required")
                program = route(Path(homes[0].strip()) / "python.exe")
                require(image["pyvenv_cfg"] == {"path": str(config), "sha256": digest(raw)}, "native Python environment configuration differs")
            else:
                program = launcher
                require(image["pyvenv_cfg"] is None, "unexpected native Python redirection")
            require(image["path"] == str(program), "native Python image route differs")
            verify({"path": str(program), "sha256": image["sha256"]})
    require(set(record["rust_observer"]) == {"path", "sha256"} and
            record["rust_observer"]["path"] == environment["rust_observer"], "native observer route differs")
    verify({"path": environment["rust_observer"], "sha256": record["rust_observer"]["sha256"]})
    require(set(record["python_environment"]) == {"root", "inventory"} and
            record["python_environment"]["root"] == environment["python_environment"] and
            complete_tree(environment["python_environment"]) == record["python_environment"]["inventory"],
            "complete private Python environment differs from actual tool capture")
    observer = record["observer_environment"]
    require(set(observer) == {"root", "inventory", "sha256"} and
            observer["root"] == environment["observer_environment"], "closed authoring environment route")
    authoring_root, runtime_root = route(observer["root"]), route(environment["python_environment"])
    require(not authoring_root.is_relative_to(runtime_root) and not runtime_root.is_relative_to(authoring_root),
            "authoring and execution environments must be distinct")
    require(route(environment["observer_python"]).is_relative_to(authoring_root), "authoring interpreter is not in its environment")
    require(complete_tree(authoring_root) == observer["inventory"], "complete authoring environment changed")
    identity = {"executable_sha256": record["tools"]["observer_python"]["sha256"], "inventory": observer["inventory"]}
    encoded = json.dumps(identity, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()
    require(digest(encoded) == observer["sha256"], "authoring environment identity differs")
    return record


def current_source_pins():
    sources = {"catalog": HERE / "catalog.json", "producer": Path(__file__).absolute(),
               "python_oracle": FIXTURES / "python_oracle.py", "rust_oracle": FIXTURES / "rust/src/main.rs",
               "rust_manifest": FIXTURES / "rust/Cargo.toml", "rust_lock": FIXTURES / "rust/Cargo.lock"}
    return {name: digest(read(path)) for name, path in sources.items()}


def complete_packages(artifact_pin, result_pin):
    artifact_path, result_path = verify(artifact_pin), verify(result_pin)
    artifact, result = data(artifact_path), data(result_path)
    require(artifact["schema"] == "snake.packages.artifacts/1" and artifact["state"] == "packaged_not_verified" and
            result["schema"] == "snake.packages.results/1" and result["state"] == "executed_passed" and
            result["selection"] == "all" and result["artifacts_sha256"] == artifact_pin["sha256"] and
            result["native"] == artifact["native"] and result["native"]["target"] == native_host()[1],
            "actual complete verified extracted-package gate required")
    require(len(result["results"]) == len(PACKAGE_GRAPHS) and sorted(row["graph"] for row in result["results"]) == sorted(PACKAGE_GRAPHS) and
            all(row["state"] == "executed_passed" for row in result["results"]), "missing/duplicate/failed package graph")
    for original in artifact["source_roots"] + artifact["staging_roots"]:
        require(not Path(original).exists(), "package preparation source is still accessible")


async def prepare(configuration, output):
    config = data(configuration)
    require(set(config) == {"schema", "host_inputs", "packages", "package_artifacts", "package_results", "license_review", "toolchain"}, "closed preparation configuration")
    require(config["schema"] == "snakebridge.ffi.development-inputs/1", "configuration schema")
    host, target = native_host()
    environment = config["host_inputs"]
    require(environment["target"] == target, "host target differs")
    for key in ("package_artifacts", "package_results", "license_review"):
        verify(config[key])
    complete_packages(config["package_artifacts"], config["package_results"])
    source_pins = current_source_pins()
    def integrity():
        require(current_source_pins() == source_pins, "development source changed during native preparation")
        verify_toolchain(config["toolchain"], environment, host, target)
        complete_packages(config["package_artifacts"], config["package_results"])
        verify(config["license_review"])
    integrity()
    output = fresh_output(output)
    output.mkdir(parents=True)
    route(output)
    await command([environment["python"], "-B", "-I", "-c", "import sys; print('.'.join(map(str, sys.version_info[:3])))"],
                  output, output / "python-version", 30)
    integrity()
    python_version = read(output / "python-version.stdout", 256).decode().strip()
    require(python_version.startswith("3.13.") and python_version.split(".")[-1].isdigit(), "actual CPython 3.13 required")
    catalog = data(HERE / "catalog.json")
    require(catalog["schema"] == "snakebridge.ffi.development-catalog/1", "catalog schema")
    expected = {row["language"] + "/" + row["family"] for row in catalog["families"]}
    require(set(config["packages"]) == expected, "every finite catalog package required exactly once")
    packages = {}
    lock = tomllib.loads(read(FIXTURES / "rust/Cargo.lock").decode())
    checksums = {(row["name"], row["version"]): row.get("checksum") for row in lock["package"]}
    for row in catalog["families"]:
        identity = row["language"] + "/" + row["family"]
        pin = config["packages"][identity]
        path = verify(pin)
        package = package_metadata(path, row["language"])
        require(package["name"].lower().replace("_", "-") == row["package"]["name"].lower().replace("_", "-") and
                package["version"] == row["package"]["version"], "wrong source package identity")
        if row["language"] == "rust":
            require(checksums[(package["name"], package["version"])] == pin["sha256"], "actual Cargo lock/archive checksum mismatch")
        packages[identity] = package | {"source": row["package"]["source"], "archive": str(path), "sha256": pin["sha256"]}
    # This build has no SDK or generated guest dependencies. Its Cargo.lock is an
    # explicit real mechanical input, never synthesized by this producer.
    integrity()
    await command([environment["cargo"], "build", "--frozen", "--offline", "--release", "--manifest-path",
                   str(FIXTURES / "rust/Cargo.toml"), "--target", target, "--target-dir", str(output / "native-build")],
                  FIXTURES / "rust", output / "native-build-command", 600)
    integrity()
    executable = output / "native-build" / target / "release" / ("snakebridge-development-oracles" + (".exe" if host == "windows" else ""))
    cases = {}
    for row in catalog["families"]:
        identity = row["language"] + "/" + row["family"]
        source = FIXTURES / ("python_oracle.py" if row["language"] == "python" else "rust/src/main.rs")
        tool = Path(environment["python"]) if row["language"] == "python" else executable
        for role in ROLES:
            integrity()
            case_id = identity + "/" + role
            case_root = output / row["language"] / row["family"] / role
            case_root.mkdir(parents=True)
            effects = case_root / "native"
            effects.mkdir()
            argv = [str(tool)] + (["-B", "-I", str(source)] if row["language"] == "python" else []) + [row["family"], role, "--root", str(effects), "--output", str(effects / "observation.json")]
            invocation = await command(argv, case_root, case_root / "command", 30)
            integrity()
            observation = data(effects / "observation.json")
            require(observation["schema"] == "snakebridge.ffi.observation/1" and observation["cleanup"] == "complete" and
                    observation["live_objects"] == 0, "native oracle unresolved")
            receipt = case_root / "native-receipt.json"
            write(receipt, {"schema": "snakebridge.ffi.oracle/1", "status": "executed_passed", "development": True,
                            "host": host, "target": target, "case": case_id, "source_sha256": digest(read(source)),
                            "executable_sha256": digest(read(tool)), "package_sha256": packages[identity]["sha256"],
                            "observation": commitment(effects / "observation.json"), "command": invocation})
            cases[case_id] = {"source": str(source), "source_sha256": digest(read(source)), "executable": str(tool),
                              "executable_sha256": digest(read(tool)), "pre_reveal_receipt": str(receipt),
                              "pre_reveal_sha256": digest(read(receipt))}
    integrity()
    write(output / "host.json", {"schema": "snakebridge.ffi.development-host/1", "status": "executed_passed",
          "host": host, "target": target, "catalog_sha256": digest(read(HERE / "catalog.json")),
          "python_version": python_version,
          "source_pins": source_pins,
          "toolchain": config["toolchain"],
          "producer": commitment(Path(__file__).absolute()), "host_inputs": environment, "packages": packages,
          "cases": cases, "package_artifacts": config["package_artifacts"], "package_results": config["package_results"],
          "license_review": config["license_review"]})


def assemble(linux, windows, output):
    native, target = native_host()
    output = fresh_output(output)
    receipts = {"linux": data(linux), "windows": data(windows)}
    catalog = data(HERE / "catalog.json")
    for host, receipt in receipts.items():
        require(receipt["schema"] == "snakebridge.ffi.development-host/1" and receipt["status"] == "executed_passed" and
                receipt["host"] == host and receipt["catalog_sha256"] == digest(read(HERE / "catalog.json")), "actual matching native receipts required")
    require(receipts["linux"]["source_pins"] == receipts["windows"]["source_pins"],
            "development producer/oracle/manifest/lock bytes differ between native hosts")
    own = receipts[native]
    require(own["target"] == target and own["source_pins"] == current_source_pins(),
            "native receipts refer to a different current source/target closure")
    verify(own["producer"])
    verify(own["license_review"])
    verify_toolchain(own["toolchain"], own["host_inputs"], native, target)
    complete_packages(own["package_artifacts"], own["package_results"])
    expected_cases = {row["language"] + "/" + row["family"] + "/" + role for row in catalog["families"] for role in ROLES}
    require(all(set(receipt["cases"]) == expected_cases for receipt in receipts.values()), "exact native case inventory required")
    for case_id, installed in own["cases"].items():
        language = case_id.split("/", 1)[0]
        require(installed["source_sha256"] == own["source_pins"][language + "_oracle"],
                "native case does not use the current authoritative oracle source")
        verify({"path": installed["source"], "sha256": installed["source_sha256"]})
        verify({"path": installed["executable"], "sha256": installed["executable_sha256"]})
        native_receipt = data(verify({"path": installed["pre_reveal_receipt"], "sha256": installed["pre_reveal_sha256"]}))
        package = own["packages"][case_id.rsplit("/", 1)[0]]
        verify({"path": package["archive"], "sha256": package["sha256"]})
        require(native_receipt["schema"] == "snakebridge.ffi.oracle/1" and native_receipt["development"] is True and
                native_receipt["status"] == "executed_passed" and native_receipt["host"] == native and
                native_receipt["target"] == own["target"] and native_receipt["case"] == case_id and
                native_receipt["source_sha256"] == installed["source_sha256"] and
                native_receipt["executable_sha256"] == installed["executable_sha256"] and
                native_receipt["package_sha256"] == package["sha256"], "native development receipt identity differs")
        invocation = native_receipt["command"]
        require(invocation["status"] == "passed" and invocation["reason"] == "exit" and invocation["exit_code"] == 0 and
                invocation["root_exit_observed"] is True and
                invocation["executable"] == {"path": installed["executable"], "sha256": installed["executable_sha256"]},
                "native command did not pass with the selected pinned executable")
        observation = data(verify(native_receipt["observation"]))
        require(observation["schema"] == "snakebridge.ffi.observation/1" and observation["cleanup"] == "complete" and
                observation["live_objects"] == 0, "native observation is unresolved")
    families = []
    for row in catalog["families"]:
        identity = row["language"] + "/" + row["family"]
        packages = {host: receipt["packages"][identity] for host, receipt in receipts.items()}
        require({key: value for key, value in packages["linux"].items() if key != "archive"} ==
                {key: value for key, value in packages["windows"].items() if key != "archive"}, "host upstream identity differs")
        package = copy.deepcopy(packages[native]); package["archive"] = {host: value["archive"] for host, value in packages.items()}
        cases = []
        for role in ROLES:
            spec = copy.deepcopy(row[role])
            scenario = spec.pop("scenario")
            reason = spec.pop("expected_reason", None)
            stage = spec.pop("expected_stage", None)
            entry = {"language": row["language"], "module": "Development." + "".join(part.capitalize() for part in row["family"].replace("_", "-").split("-")) + "." + role.title().replace("_", ""),
                     "profile": "linked", "runtime_observation": True, "modules": row["modules"],
                     "handler": {"allowed_access_profiles": ["contract_bound"], "capabilities": {"copied": True, "serial": True, "scoped_buffer": True},
                                 "supported_limits": LIMITS, "configured_hard_ms": 30000, "session_principal_policy_ref": "ffi-development"}} | spec
            if row["language"] == "rust":
                entry.update({key: row[key] for key in ("dependency_alias", "features", "default_features")})
            else:
                entry["python_version"] = receipts[native]["python_version"]
            installed = {host: copy.deepcopy(receipt["cases"][identity + "/" + role]) for host, receipt in receipts.items()}
            source_hashes = {value.pop("source_sha256") for value in installed.values()}
            require(len(source_hashes) == 1, "oracle source differs between hosts")
            cases.append({"id": role, "role": role, "entry": entry, "oracle": {"source_sha256": source_hashes.pop(), "argv": [row["family"], role], "hosts": installed},
                          "scenario": scenario, "expected_reason": reason, "expected_stage": stage})
        families.append({"language": row["language"], "family": row["family"], "upstream_family": row["upstream_family"], "package": package, "cases": cases})
    write(output, {"schema": "snakebridge.ffi.development/1", "families": families,
                   "host_inputs": {host: receipt["host_inputs"] for host, receipt in receipts.items()},
                   "toolchains": {host: receipt["toolchain"] for host, receipt in receipts.items()},
                   "package_artifacts": own["package_artifacts"]["path"], "package_results": own["package_results"]["path"]})


def parse_cli(argv=None):
    parser = argparse.ArgumentParser(allow_abbrev=False)
    sub = parser.add_subparsers(dest="action", required=True)
    prepare_parser = sub.add_parser("prepare", allow_abbrev=False)
    prepare_parser.add_argument("--configuration", required=True, type=Path)
    prepare_parser.add_argument("--output", required=True, type=Path)
    assembly = sub.add_parser("assemble", allow_abbrev=False)
    assembly.add_argument("--linux", required=True, type=Path)
    assembly.add_argument("--windows", required=True, type=Path)
    assembly.add_argument("--output", required=True, type=Path)
    argv = list(sys.argv[1:] if argv is None else argv)
    words = argv[:argv.index("--")] if "--" in argv else argv
    singletons = [word.partition("=")[0] for word in words if word.startswith("--")]
    if len(singletons) != len(set(singletons)):
        parser.error("duplicate singleton option")
    return parser.parse_args(argv)


def main():
    args = parse_cli()
    if args.action == "prepare":
        asyncio.run(prepare(args.configuration, args.output))
    else:
        assemble(args.linux, args.windows, args.output)


if __name__ == "__main__":
    main()
