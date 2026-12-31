"""Causal producer regressions; these are not development/holdout FFI passes."""
from __future__ import annotations

import asyncio
from contextlib import redirect_stderr
import gzip
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import struct
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

SOURCE = Path(__file__).absolute().parents[1] / "qualification/development/prepare.py"
SPEC = importlib.util.spec_from_file_location("development_preparation", SOURCE)
producer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(producer)
METADATA = b"Name: fixture\nVersion: 1.0\nLicense-Expression: MIT\n\n"


def temporary_directory(prefix):
    # Some confined hosts have no usable system /tmp and tempfile falls back to
    # cwd. Choose an explicit private parent outside the governed repository so
    # the production outside-source guard remains part of the tested path.
    repository = SOURCE.parents[4]
    scratch = Path(os.environ.get("SNAKE_TEST_SCRATCH", str(repository.parent))).absolute()
    producer.route(scratch)
    producer.require(scratch.is_dir() and not scratch.is_relative_to(repository),
                     "test scratch must be an existing directory outside the repository")
    return tempfile.TemporaryDirectory(prefix=prefix, dir=scratch)


class ProducerInputs(unittest.TestCase):
    def test_cli_retains_no_last_wins_ambiguity_and_refuses_abbreviated_pins(self):
        selected = producer.parse_cli(["prepare", "--configuration", "/actual/input", "--output", "/actual/output"])
        self.assertEqual(selected.configuration, Path("/actual/input"))
        for args in [
            ["prepare", "--configuration", "/one", "--configuration", "/two", "--output", "/out"],
            ["assemble", "--linux", "/one", "--windows", "/two", "--output", "/out", "--output=/replacement"],
            ["prepare", "--config", "/one", "--output", "/out"],
            ["prepare", "--configuration", "/one", "--output", "/out", "--linux", "/other-action"]
        ]:
            with self.subTest(args=args), redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as refused:
                producer.parse_cli(args)
            self.assertEqual(refused.exception.code, 2)

    def setUp(self):
        self.temporary = temporary_directory("ffi-producer-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).absolute()

    def archive(self, names, *, zipped):
        path = self.root / ("package.zip" if zipped else "package.tar.gz")
        if zipped:
            with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
                for name, content in names:
                    archive.writestr(name, content)
        else:
            with tarfile.open(path, "w:gz", format=tarfile.PAX_FORMAT) as archive:
                for name, content in names:
                    row = tarfile.TarInfo(name)
                    row.size, row.mtime = len(content), 1.25
                    archive.addfile(row, io.BytesIO(content))
        return path

    def test_zip_and_streamed_pax_metadata_are_actual_archive_values(self):
        for zipped in (True, False):
            path = self.archive([("fixture-1.0/PKG-INFO", METADATA), ("fixture-1.0/source.py", b"value = 1\n")], zipped=zipped)
            self.assertEqual(producer.package_metadata(path, "python"), {"name": "fixture", "version": "1.0", "license": "MIT"})

    def test_zip_bounds_precede_zipfile_allocation(self):
        path = self.archive([("fixture-1.0/PKG-INFO", METADATA)], zipped=True)
        value = bytearray(path.read_bytes())
        central = value.index(b"PK\x01\x02")
        struct.pack_into("<L", value, central + 24, 67108865)
        path.write_bytes(value)
        with patch.object(producer.zipfile, "ZipFile", side_effect=AssertionError("allocated before admission")) as constructor:
            with self.assertRaisesRegex(ValueError, "ZIP record bounds"):
                producer.package_metadata(path, "python")
            constructor.assert_not_called()

    def test_zip_directory_count_and_crc_are_enforced(self):
        path = self.archive([("fixture-1.0/PKG-INFO", METADATA)], zipped=True)
        original = path.read_bytes()
        value = bytearray(original)
        end = value.rindex(b"PK\x05\x06")
        struct.pack_into("<H", value, end + 8, 2)
        struct.pack_into("<H", value, end + 10, 2)
        path.write_bytes(value)
        with self.assertRaisesRegex(ValueError, "directory record"):
            producer.package_metadata(path, "python")
        value = bytearray(original)
        central = value.index(b"PK\x01\x02")
        struct.pack_into("<L", value, central + 16, 1)
        path.write_bytes(value)
        with self.assertRaisesRegex(ValueError, "CRC"):
            producer.package_metadata(path, "python")

    def test_tar_extension_bound_precedes_payload_read(self):
        row = tarfile.TarInfo("PaxHeader")
        row.type, row.size = tarfile.XHDTYPE, 1048577
        path = self.root / "large-pax.tar"
        path.write_bytes(row.tobuf())
        with self.assertRaisesRegex(ValueError, "extended TAR metadata bound"):
            producer.package_metadata(path, "python")

    def test_tar_payload_bound_precedes_payload_read(self):
        row = tarfile.TarInfo("fixture-1.0/data")
        row.size = 67108865
        path = self.root / "large-file.tar"
        path.write_bytes(row.tobuf())
        with self.assertRaisesRegex(ValueError, "TAR entry size"):
            producer.package_metadata(path, "python")

    def test_names_case_components_and_special_files_fail(self):
        for zipped in (True, False):
            path = self.archive([("Fixture/a", b"a"), ("fixture/PKG-INFO", METADATA)], zipped=zipped)
            with self.assertRaisesRegex(ValueError, "case-aliased"):
                producer.package_metadata(path, "python")
            path = self.archive([("fixture/../PKG-INFO", METADATA)], zipped=zipped)
            with self.assertRaisesRegex(ValueError, "unsafe package name"):
                producer.package_metadata(path, "python")
        path = self.root / "linked.tar.gz"
        with tarfile.open(path, "w:gz") as archive:
            row = tarfile.TarInfo("fixture/link")
            row.type, row.linkname = tarfile.SYMTYPE, "elsewhere"
            archive.addfile(row)
        with self.assertRaisesRegex(ValueError, "links/special"):
            producer.package_metadata(path, "python")

    def test_gzip_end_integrity_is_not_skipped_after_tar_end(self):
        path = self.archive([("fixture-1.0/PKG-INFO", METADATA)], zipped=False)
        path.write_bytes(path.read_bytes()[:-8])
        with self.assertRaises(EOFError):
            producer.package_metadata(path, "python")

    def test_output_traversal_or_linked_ancestor_refused_before_creation(self):
        with self.assertRaisesRegex(ValueError, "canonical absolute"):
            producer.fresh_output(self.root / ".." / "escaped")
        target = self.root / "real"
        target.mkdir()
        link = self.root / "linked"
        link.symlink_to(target, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "linked or reparse"):
            producer.fresh_output(link / "output")
        self.assertFalse((target / "output").exists())
        with self.assertRaisesRegex(ValueError, "outside repository"):
            producer.fresh_output(SOURCE.parent / "test-output-must-not-exist")

    def test_complete_environment_includes_bytecode_and_target_named_files(self):
        (self.root / "__pycache__").mkdir()
        (self.root / "target").mkdir()
        bytecode = self.root / "__pycache__/fixture.pyc"
        bytecode.write_bytes(b"first importable bytes")
        (self.root / "target/module.py").write_text("value = 1\n")
        before = producer.complete_tree(self.root)
        self.assertEqual([row["path"] for row in before], ["__pycache__/fixture.pyc", "target/module.py"])
        bytecode.write_bytes(b"other importable bytes")
        self.assertNotEqual(producer.complete_tree(self.root), before)

    def test_assembly_rejects_mutually_matching_but_stale_current_sources(self):
        catalog_hash = producer.digest(producer.read(producer.HERE / "catalog.json"))
        receipts = {name: {"schema": "snakebridge.ffi.development-host/1", "status": "executed_passed",
            "host": name, "target": "x86_64-unknown-linux-gnu", "catalog_sha256": catalog_hash,
            "source_pins": {"producer": "previous source identity"}} for name in ("linux", "windows")}
        actual_data = producer.data
        def data(path):
            return receipts[str(path)] if str(path) in receipts else actual_data(path)
        with patch.object(producer, "data", data), patch.object(producer, "native_host", return_value=("linux", "x86_64-unknown-linux-gnu")), \
                patch.object(producer, "current_source_pins", return_value={"producer": "current source identity"}):
            with self.assertRaisesRegex(ValueError, "current source/target closure"):
                producer.assemble("linux", "windows", self.root / "manifest.json")
        self.assertFalse((self.root / "manifest.json").exists())


class ProducerCommands(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.temporary = temporary_directory("ffi-command-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).absolute()
        self.python = str(Path(sys.executable).resolve())

    async def test_real_post_spawn_io_error_reaps_root_and_retains_failure(self):
        original_open = Path.open
        def open_path(path, *args, **kwargs):
            if path == self.root / "command.stdout" and args == ("xb",):
                raise OSError("injected post-spawn output failure")
            return original_open(path, *args, **kwargs)
        with patch.object(Path, "open", open_path):
            with self.assertRaisesRegex(ValueError, "native command failed"):
                await producer.command([self.python, "-I", "-c", "import threading; threading.Event().wait()"],
                                       self.root, self.root / "command", 5)
        result = json.loads((self.root / "command.json").read_text())
        self.assertEqual((result["status"], result["reason"]), ("failed", "OSError"))
        self.assertTrue(result["root_exit_observed"])
        self.assertIsInstance(result["pid"], int)
        self.assertEqual(result["descendant_cessation"], "not_inferred")

    async def test_cancellation_during_acquisition_retains_owned_child(self):
        original_create = asyncio.create_subprocess_exec
        acquired, release = asyncio.Event(), asyncio.Event()
        children = []
        async def create(*args, **kwargs):
            child = await original_create(*args, **kwargs)
            children.append(child)
            acquired.set()
            await release.wait()
            return child
        with patch.object(producer.asyncio, "create_subprocess_exec", create):
            task = asyncio.create_task(producer.command([self.python, "-I", "-c", "import threading; threading.Event().wait()"],
                                                       self.root, self.root / "command", 5))
            await asyncio.wait_for(acquired.wait(), 5)
            task.cancel()
            release.set()
            with self.assertRaisesRegex(ValueError, "native command failed"):
                await asyncio.wait_for(task, 5)
        self.assertIsNotNone(children[0].returncode)
        result = json.loads((self.root / "command.json").read_text())
        self.assertEqual(result["reason"], "CancelledError")
        self.assertEqual(result["pid"], children[0].pid)
        self.assertTrue(result["root_exit_observed"])

    async def test_executable_route_is_validated_before_launch(self):
        link = self.root / "python-link"
        link.symlink_to(self.python)
        with patch.object(producer.asyncio, "create_subprocess_exec", side_effect=AssertionError("must not launch")) as create:
            with self.assertRaisesRegex(ValueError, "linked or reparse"):
                await producer.command([str(link), "-V"], self.root, self.root / "command", 1)
            create.assert_not_called()

    async def test_repeated_cancellation_cannot_abandon_late_creation_owner(self):
        original_create, original_retain = asyncio.create_subprocess_exec, producer.retain_owner
        acquired, release, cleanup_waiting = asyncio.Event(), asyncio.Event(), asyncio.Event()
        children = []
        async def create(*args, **kwargs):
            child = await original_create(*args, **kwargs)
            children.append(child)
            acquired.set()
            await release.wait()
            return child
        async def retain(future):
            cleanup_waiting.set()
            return await original_retain(future)
        with patch.object(producer.asyncio, "create_subprocess_exec", create), patch.object(producer, "retain_owner", retain):
            task = asyncio.create_task(producer.command([self.python, "-I", "-c", "import threading; threading.Event().wait()"],
                                                       self.root, self.root / "command", 5))
            await asyncio.wait_for(acquired.wait(), 5)
            task.cancel()
            await asyncio.wait_for(cleanup_waiting.wait(), 5)
            task.cancel()
            release.set()
            try:
                with self.assertRaisesRegex(ValueError, "native command failed"):
                    await asyncio.wait_for(task, 5)
            finally:
                if children[0].returncode is None:
                    children[0].kill()
                    await children[0].wait()
                    self.fail("test cleanup had to kill an abandoned child")
        result = json.loads((self.root / "command.json").read_text())
        self.assertEqual(result["pid"], children[0].pid)
        self.assertTrue(result["root_exit_observed"])
        self.assertEqual((result["status"], result["reason"]), ("failed", "CancelledError"))

    async def test_original_acquisition_intent_and_pending_record_precede_late_cleanup(self):
        original_create, original_write = asyncio.create_subprocess_exec, producer.write
        acquired, release, pending_written = asyncio.Event(), asyncio.Event(), asyncio.Event()
        children, intent_bytes = [], []
        intent_path = self.root / "command.acquisition-intent.json"
        pending_path = self.root / "command.acquisition-pending.json"
        async def create(*args, **kwargs):
            intent_bytes.append(intent_path.read_bytes())
            child = await original_create(*args, **kwargs)
            children.append(child)
            acquired.set()
            await release.wait()
            return child
        def write(path, value):
            original_write(path, value)
            if path == pending_path:
                pending_written.set()
        with patch.object(producer.asyncio, "create_subprocess_exec", create), patch.object(producer, "write", write):
            task = asyncio.create_task(producer.command([self.python, "-I", "-c", "import threading; threading.Event().wait()"],
                                                       self.root, self.root / "command", 0.1))
            try:
                await asyncio.wait_for(acquired.wait(), 5)
                await asyncio.wait_for(pending_written.wait(), 5)
                self.assertFalse(task.done())
                self.assertFalse((self.root / "command.json").exists())
                self.assertIsNone(children[0].returncode)
                intent, pending = json.loads(intent_bytes[0]), json.loads(pending_path.read_bytes())
                self.assertEqual(intent["owner_pid"], os.getpid())
                self.assertEqual(pending, intent | {"phase": "pending"})
                self.assertIsNone(pending["child_pid"])
                release.set()
                with self.assertRaisesRegex(ValueError, "native command failed"):
                    await asyncio.wait_for(task, 5)
            finally:
                release.set()
                if children and children[0].returncode is None:
                    children[0].kill()
                    await children[0].wait()
                    self.fail("test cleanup had to kill an abandoned child")
        result = json.loads((self.root / "command.json").read_bytes())
        self.assertEqual((result["status"], result["reason"]), ("failed", "TimeoutError"))
        self.assertEqual(result["attempt"], pending["attempt"])
        self.assertEqual(result["pid"], children[0].pid)
        self.assertTrue(result["root_exit_observed"])
        self.assertEqual(intent_path.read_bytes(), intent_bytes[0])
        self.assertEqual(json.loads(pending_path.read_bytes()), pending)


if __name__ == "__main__":
    unittest.main()
