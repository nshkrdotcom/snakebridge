"""Unit tests for Phase 3 general Python guest lowering and unlocked Guest receivers."""

import json
import os
import tempfile
import unittest
from pathlib import Path

from snakebridge_guest.guest import Guest
from snakebridge_guest.linked import Handler, dump_value, load_value
from snakebridge_guest.values import Handle


def _scope():
    return {
        "authority_id": "auth",
        "authority_epoch": "1" * 32,
        "domain_id": "worker",
        "domain_epoch": "2" * 32,
        "id": "3" * 32,
        "owner_id": "owner",
        "generation": 0,
        "pool": None,
    }


def _scope_wire():
    return {
        "type": "map",
        "value": [
            ["authority_epoch", {"type": "string", "value": "1" * 32}],
            ["authority_id", {"type": "string", "value": "auth"}],
            ["domain_epoch", {"type": "string", "value": "2" * 32}],
            ["domain_id", {"type": "string", "value": "worker"}],
            ["generation", {"type": "integer", "value": "0"}],
            ["id", {"type": "string", "value": "3" * 32}],
            ["owner_id", {"type": "string", "value": "owner"}],
            ["pool", {"type": "null"}],
        ],
    }


class Phase3PythonGuestTest(unittest.TestCase):
    def test_failed_cleanup_attempts_remaining_objects_and_latches(self):
        closed = []
        class Item:
            def close(self):
                closed.append(self)
                if self is bad:
                    raise RuntimeError("failed")
        bad, good = Item(), Item()
        h = object.__new__(Handler)
        h.scope = {"id": "test"}
        h.cleanup_failed = False
        entry = ({}, "item", bad, "close")
        h.objects = {"a": entry, "b": ({}, "item", good, "close")}
        request = (None, {"name": "close_scope"}, h.scope)
        for _ in range(2):
            self.assertEqual(h.invoke(request, 10)[1]["code"], "cleanup_unresolved")
        self.assertEqual(closed, [bad, good])
        h.cleanup_failed = False
        h.abort((None, None, ("put", (entry, []))))
        self.assertTrue(h.cleanup_failed)
        h.objects = {"a": entry, "b": ({}, "item", good, "close")}
        h.close_all()
        self.assertEqual(closed, [bad, good, bad, bad, good])

    def test_release_never_acknowledges_missing_declared_finalizer(self):
        h = object.__new__(Handler)
        h.scope = {"id": "test"}
        h.cleanup_failed = False
        handle = {"id": "a"}
        h.objects = {"a": (handle, "resource", object(), "close")}
        payload = {"type": "list", "value": [{"type": "handle", "value": handle}]}
        request = (None, {"name": "release", "payload": payload}, h.scope)
        self.assertEqual(h.invoke(request, 10)[1]["code"], "cleanup_unresolved")
        self.assertTrue(h.cleanup_failed)

    def test_closed_structured_codecs(self):
        rec_spec = {
            "record": [
                {"name": "name", "type": "string", "required": True},
                {"name": "count", "type": "u32", "required": False},
            ]
        }
        wire = dump_value({"name": "ok", "count": 7}, rec_spec)
        self.assertEqual(load_value(wire, rec_spec), {"name": "ok", "count": 7})

        enum_spec = {"enum": {"repr": "string", "values": ["red", "blue"]}}
        self.assertEqual(load_value(dump_value("red", enum_spec), enum_spec), "red")
        with self.assertRaises(ValueError):
            dump_value("green", enum_spec)

        flags_spec = {"flags": 0b1011}
        self.assertEqual(load_value(dump_value(0b1001, flags_spec), flags_spec), 0b1001)
        with self.assertRaises(ValueError):
            dump_value(0b0100, flags_spec)

        var_spec = {"variant": {"ok": "i64", "err": "string"}}
        self.assertEqual(
            load_value(dump_value({"tag": "ok", "value": 42}, var_spec), var_spec),
            {"tag": "ok", "value": 42},
        )

        tup_spec = {"tuple": ["i64", "string"]}
        self.assertEqual(load_value(dump_value((3, "hi"), tup_spec), tup_spec), (3, "hi"))

    def test_linked_handler_construct_method_attr_consume_and_callbuilder_defaults(self):
        import io
        from snakebridge_guest.linked import file_digest
        import sys

        origin = sys._base_executable if sys.platform == "win32" else sys.executable
        io_sha = file_digest(origin)
        op_id = "a" * 64
        if_id = "b" * 64
        bind_id = "c" * 64
        ref = {"operation_id": op_id, "interface_id": if_id}

        exports = [
            {
                "name": "bytes_io",
                "language": "python",
                "library": "io",
                "symbol": "BytesIO",
                "call_kind": "construct",
                "receiver_type": "BytesIO",
                "finalizer": "close",
                "source_sha256": io_sha,
                "binding_id": bind_id,
                "ref": ref,
                "keywords": ["initial_bytes"],
                "parameters": [
                    {"name": "initial_bytes", "type": "bytes", "required": False, "nullable": False}
                ],
                "output": {"handle": "bytes_io"},
            },
            {
                "name": "bytes_io_close",
                "language": "python",
                "library": "io",
                "symbol": "BytesIO.close",
                "call_kind": "method",
                "receiver_type": "BytesIO",
                "source_sha256": io_sha,
                "binding_id": bind_id,
                "ref": ref,
                "keywords": [],
                "parameters": [
                    {"name": "self", "type": {"handle": "bytes_io"}, "required": True, "mode": "consume"}
                ],
                "output": "unit",
            },
            {
                "name": "bytes_io_closed",
                "language": "python",
                "library": "io",
                "symbol": "BytesIO.closed",
                "call_kind": "attr",
                "receiver_type": "BytesIO",
                "source_sha256": io_sha,
                "binding_id": bind_id,
                "ref": ref,
                "keywords": [],
                "parameters": [
                    {"name": "self", "type": {"handle": "bytes_io"}, "required": True, "mode": "borrow"}
                ],
                "output": "boolean",
            },
            {
                "name": "bytes_io_getvalue",
                "language": "python",
                "library": "io",
                "symbol": "BytesIO.getvalue",
                "call_kind": "method",
                "receiver_type": "BytesIO",
                "source_sha256": io_sha,
                "binding_id": bind_id,
                "ref": ref,
                "keywords": [],
                "parameters": [
                    {"name": "self", "type": {"handle": "bytes_io"}, "required": True, "mode": "borrow"}
                ],
                "output": "bytes",
            },
        ]

        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "exports.json"
            p.write_text(json.dumps(exports), encoding="utf-8")
            h = Handler(str(p), "dep")
            scope = _scope()

            # Open scope
            prep = h.prepare({"namespace": "snakepit.resource", "name": "open_scope", "payload": _scope_wire()}, None)
            staged = h.invoke(prep, 1000)
            h.commit(staged)

            # CallBuilder omit: initial_bytes omitted -> empty BytesIO
            prep = h.prepare(
                {"namespace": "python", "name": "bytes_io", "ref": ref, "payload": {"type": "slots", "value": []}},
                scope,
            )
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            handle_empty = staged[0]
            self.assertEqual(handle_empty["type"], "handle")
            self.assertEqual(handle_empty["value"]["kind"], "bytes_io")

            # Construct with bytes
            prep = h.prepare(
                {
                    "namespace": "python",
                    "name": "bytes_io",
                    "ref": ref,
                    "payload": {"type": "slots", "value": [["initial_bytes", {"type": "bytes", "value": b"abc"}]]},
                },
                scope,
            )
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            handle_abc = staged[0]

            # Method call
            prep = h.prepare(
                {
                    "namespace": "python",
                    "name": "bytes_io_getvalue",
                    "ref": ref,
                    "payload": {"type": "slots", "value": [["self", handle_abc]]},
                },
                scope,
            )
            res, err, _ = h.invoke(prep, 1000)
            self.assertIsNone(err)
            self.assertEqual(res, {"type": "bytes", "value": b"abc"})

            # Attr call
            prep = h.prepare(
                {
                    "namespace": "python",
                    "name": "bytes_io_closed",
                    "ref": ref,
                    "payload": {"type": "slots", "value": [["self", handle_abc]]},
                },
                scope,
            )
            res, err, _ = h.invoke(prep, 1000)
            self.assertIsNone(err)
            self.assertEqual(res, {"type": "boolean", "value": False})

            # Consume method removes handle on commit
            prep = h.prepare(
                {
                    "namespace": "python",
                    "name": "bytes_io_close",
                    "ref": ref,
                    "payload": {"type": "slots", "value": [["self", handle_abc]]},
                },
                scope,
            )
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            with self.assertRaises(ValueError):
                h.prepare(
                    {
                        "namespace": "python",
                        "name": "bytes_io_closed",
                        "ref": ref,
                        "payload": {"type": "slots", "value": [["self", handle_abc]]},
                    },
                    scope,
                )

            # close_scope runs finalizer on remaining handle
            raw_obj = h.objects[handle_empty["value"]["id"]][2]
            self.assertFalse(raw_obj.closed)
            prep = h.prepare({"namespace": "snakepit.resource", "name": "close_scope", "payload": {"type": "null"}}, scope)
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            self.assertTrue(raw_obj.closed)
            self.assertEqual(len(h.objects), 0)

    def test_guest_contract_bound_allows_receiver_method_and_attr(self):
        table = {
            "schema": "snakebridge.python.exports/2",
            "generation_id": "gen1",
            "exports": [
                {
                    "operation_id": "op_ctor",
                    "interface_id": "if_ctor",
                    "binding_id": "b1",
                    "kind": "construct",
                    "module": "decimal",
                    "path": ["Decimal"],
                    "receiver": False,
                },
                {
                    "operation_id": "op_meth",
                    "interface_id": "if_meth",
                    "binding_id": "b2",
                    "kind": "method",
                    "module": None,
                    "path": ["is_finite"],
                    "receiver": True,
                },
                {
                    "operation_id": "op_attr",
                    "interface_id": "if_attr",
                    "binding_id": "b3",
                    "kind": "attr",
                    "module": None,
                    "path": ["real"],
                    "receiver": True,
                },
            ],
        }
        g = Guest("worker", "2" * 32, trust_profile="contract_bound", export_table=table)
        scope = _scope()
        g.open_scope(scope)
        handle = g.invoke(
            scope,
            {
                "namespace": "snakebridge.python/2",
                "name": "construct",
                "ref": {"operation_id": "op_ctor", "interface_id": "if_ctor"},
                "payload": {
                    "module": "decimal",
                    "path": ["Decimal"],
                    "args": ["12.5"],
                    "kwargs": {},
                    "result_policy": {"mode": "ref"},
                },
            },
        )
        self.assertIsInstance(handle, Handle)
        self.assertEqual(
            g.invoke(
                scope,
                {
                    "namespace": "snakebridge.python/2",
                    "name": "method",
                    "ref": {"operation_id": "op_meth", "interface_id": "if_meth"},
                    "payload": {
                        "receiver": handle,
                        "path": ["is_finite"],
                        "args": [],
                        "kwargs": {},
                        "result_policy": {"mode": "copy"},
                    },
                },
            ),
            True,
        )
        g.close_scope(scope)

    def test_dynamic_value_roundtrip_and_bounds(self):
        from collections import namedtuple
        from snakebridge_guest.linked import (
            ConversionLimit,
            dump_value,
            load_value,
            valid_type_spec,
        )

        self.assertTrue(valid_type_spec("dynamic"))
        Pair = namedtuple("Pair", ["label", "payload"])
        sample = {
            "none": None,
            "flag": True,
            "num": -42,
            "flt": 2.5,
            "txt": "héllo",
            "raw": b"\x00\xff",
            "ba": bytearray(b"abc"),
            "tup": Pair("ok", [1, b"x"]),
        }
        for number, size in [(True, 1), (42, 8), (1.5, 8)]:
            exact = [number, b"x" * (1_048_576 - size)]
            payload = dump_value(exact, "dynamic")
            self.assertEqual(load_value(payload, "dynamic"), exact)
            payload["value"][1]["value"] += b"x"
            with self.assertRaises(ConversionLimit):
                load_value(payload, "dynamic")
        with self.assertRaises(ConversionLimit):
            dump_value({str(i): None for i in range(5000)}, "dynamic")
        wire = dump_value(sample, "dynamic")
        restored = load_value(wire, "dynamic")
        self.assertEqual(
            restored,
            {
                "none": None,
                "flag": True,
                "num": -42,
                "flt": 2.5,
                "txt": "héllo",
                "raw": b"\x00\xff",
                "ba": b"abc",
                "tup": ["ok", [1, b"x"]],
            },
        )
        # Reject uncopyable objects, non-finite floats, oversized ints, and byte/depth limits
        with self.assertRaises(ValueError):
            dump_value(object(), "dynamic")
        with self.assertRaises(ValueError):
            dump_value(float("nan"), "dynamic")
        with self.assertRaises(ConversionLimit):
            dump_value(2**63, "dynamic")
        with self.assertRaises(ConversionLimit):
            dump_value(b"a" * (1_048_576 + 1), "dynamic")
        deep = None
        for _ in range(40):
            deep = [deep]
        with self.assertRaises(ConversionLimit):
            dump_value(deep, "dynamic")


if __name__ == "__main__":
    unittest.main()
