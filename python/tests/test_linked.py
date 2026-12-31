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
    return {'authority_id': 'auth', 'authority_epoch': '1' * 32, 'domain_id': 'worker', 'domain_epoch': '2' * 32, 'id': '3' * 32, 'owner_id': 'owner', 'generation': 0, 'pool': None}

def _scope_wire():
    return {'type': 'map', 'value': [['authority_epoch', {'type': 'string', 'value': '1' * 32}], ['authority_id', {'type': 'string', 'value': 'auth'}], ['domain_epoch', {'type': 'string', 'value': '2' * 32}], ['domain_id', {'type': 'string', 'value': 'worker'}], ['generation', {'type': 'integer', 'value': '0'}], ['id', {'type': 'string', 'value': '3' * 32}], ['owner_id', {'type': 'string', 'value': 'owner'}], ['pool', {'type': 'null'}]]}
from snakepit_guest.context import SessionContext, LIMITS, Complete, Unresolved, Refused

def factory_context(path):
    import hashlib
    from pathlib import Path
    return SessionContext(dict(worker_id='worker', authority_id='auth', authority_epoch='1' * 32, domain_epoch='2' * 32, session_id='4' * 32, incarnation_id='2' * 32, custody_ref=None), hashlib.sha256(Path(path).read_bytes()).hexdigest(), 'e' * 64, 3, 4, 'contract_bound', dict(kind='local_host', subject='host', tenant=None, delegation_id=None), dict(copied=True, serial=True, scoped_buffer=True), dict(LIMITS))

class Phase3PythonGuestTest(unittest.TestCase):

    def test_class_and_static_calls_have_no_instance_handle(self):
        import sys
        from snakebridge_guest.linked import file_digest
        origin = sys._base_executable if sys.platform == "win32" else sys.executable
        ref = {"operation_id": "a" * 64, "interface_hash": "b" * 64}
        common = dict(language="python", library="builtins", source_sha256=file_digest(origin),
                      binding_id="c" * 64, ref=ref)
        def argument(name, kind, passing):
            return dict(name=name, type="bytes", required=True, nullable=False, mode="copy", kind=kind, passing=passing)
        rows = [dict(common, name="from_bytes", symbol="int.from_bytes", call_kind="class_method",
                     parameters=[argument("bytes", "positional_or_keyword", "keyword")], output="i64"),
                dict(common, name="translation", symbol="bytes.maketrans", call_kind="static_method",
                     parameters=[argument("frm", "positional_only", "positional"),
                                 argument("to", "positional_only", "positional")], output="bytes")]
        with tempfile.TemporaryDirectory(prefix="bridge-static-") as directory:
            path = Path(directory) / "exports.json"
            path.write_text(json.dumps(rows))
            handler = Handler(path, factory_context(path))
            for name, values, expected in [("from_bytes", [("bytes", b"\x00\xff")], int.from_bytes(b"\x00\xff")),
                    ("translation", [("frm", b"ab"), ("to", b"AB")], bytes.maketrans(b"ab", b"AB"))]:
                operation = dict(namespace="python", name=name, ref=ref,
                    payload={"type": "slots", "value": [[key, dump_value(value, "bytes")] for key, value in values]})
                prepared = handler.prepare(operation, None)
                staged = handler.invoke(prepared, 1000)
                self.assertIsNone(staged[1])
                self.assertEqual(load_value(staged[0], "i64" if name == "from_bytes" else "bytes"), expected)
                handler.commit(staged)
            self.assertEqual(handler.close_all(), Complete())

    def test_failed_cleanup_attempts_remaining_objects_and_latches(self):
        closed = []

        class Item:

            def close(self):
                closed.append(self)
                if self is bad:
                    raise RuntimeError('failed')
        bad, good = (Item(), Item())
        h = object.__new__(Handler)
        h.scope = {'id': 'test'}
        h.cleanup_failed = False
        entry = ({}, 'item', bad, 'close')
        h.objects = {'a': entry, 'b': ({}, 'item', good, 'close')}
        request = (None, {'name': 'close_scope'}, h.scope)
        for _ in range(2):
            self.assertEqual(h.invoke(request, 10)[1]['code'], 'cleanup_unresolved')
        self.assertEqual(closed, [bad, good])
        first = h.close_all()
        self.assertIsInstance(first, Unresolved)
        self.assertIs(h.close_all(), first)
        self.assertEqual(closed, [bad, good])
        self.assertEqual(set(h.objects), {'a'})
        self.assertIn('a', h._retired)
        other = object.__new__(Handler)
        other.scope, other.objects, other.cleanup_failed = ({'id': 'another'}, {}, False)
        staged = (None, None, ('put', (({'id': 'provisional'}, 'item', bad, 'close'), [])))
        other._active = staged
        receipt = other.abort(staged)
        self.assertIsInstance(receipt, Unresolved)
        self.assertIs(other.abort(staged), receipt)
        self.assertIs(other.close_all(), other.close_all())
        self.assertEqual(closed, [bad, good, bad])

    def test_release_never_acknowledges_missing_declared_finalizer(self):
        h = object.__new__(Handler)
        h.scope = {'id': 'test'}
        h.cleanup_failed = False
        handle = {'id': 'a'}
        h.objects = {'a': (handle, 'resource', object(), 'close')}
        payload = {'type': 'list', 'value': [{'type': 'handle', 'value': handle}]}
        request = (None, {'name': 'release', 'payload': payload}, h.scope)
        self.assertEqual(h.invoke(request, 10)[1]['code'], 'cleanup_unresolved')
        self.assertTrue(h.cleanup_failed)

    def test_closed_structured_codecs(self):
        rec_spec = {'record': [{'name': 'name', 'type': 'string', 'required': True}, {'name': 'count', 'type': 'u32', 'required': False}]}
        wire = dump_value({'name': 'ok', 'count': 7}, rec_spec)
        self.assertEqual(load_value(wire, rec_spec), {'name': 'ok', 'count': 7})
        enum_spec = {'enum': {'repr': 'string', 'values': ['red', 'blue']}}
        self.assertEqual(load_value(dump_value('red', enum_spec), enum_spec), 'red')
        with self.assertRaises(ValueError):
            dump_value('green', enum_spec)
        flags_spec = {'flags': 11}
        self.assertEqual(load_value(dump_value(9, flags_spec), flags_spec), 9)
        with self.assertRaises(ValueError):
            dump_value(4, flags_spec)
        var_spec = {'variant': {'ok': 'i64', 'err': 'string'}}
        self.assertEqual(load_value(dump_value({'tag': 'ok', 'value': 42}, var_spec), var_spec), {'tag': 'ok', 'value': 42})
        tup_spec = {'tuple': ['i64', 'string']}
        self.assertEqual(load_value(dump_value((3, 'hi'), tup_spec), tup_spec), (3, 'hi'))

    def test_linked_handler_construct_method_attr_consume_and_callbuilder_defaults(self):
        import io
        from snakebridge_guest.linked import file_digest
        import sys
        origin = sys._base_executable if sys.platform == 'win32' else sys.executable
        io_sha = file_digest(origin)
        op_id = 'a' * 64
        if_id = 'b' * 64
        bind_id = 'c' * 64
        ref = {'operation_id': op_id, 'interface_hash': if_id}
        exports = [{'name': 'bytes_io', 'language': 'python', 'library': 'io', 'symbol': 'BytesIO', 'call_kind': 'construct', 'receiver_type': 'BytesIO', 'finalizer': 'close', 'source_sha256': io_sha, 'binding_id': bind_id, 'ref': ref, 'parameters': [{'name': 'initial_bytes', 'type': 'bytes', 'required': False, 'nullable': False, 'mode': 'copy', 'kind': 'positional_or_keyword', 'passing': 'keyword'}], 'output': {'handle': 'bytes_io'}}, {'name': 'bytes_io_close', 'language': 'python', 'library': 'io', 'symbol': 'BytesIO.close', 'call_kind': 'method', 'receiver_type': 'BytesIO', 'source_sha256': io_sha, 'binding_id': bind_id, 'ref': ref, 'parameters': [{'name': 'self', 'type': {'handle': 'bytes_io'}, 'required': True, 'mode': 'consume', 'nullable': False, 'kind': 'positional_only', 'passing': 'receiver'}], 'output': 'unit'}, {'name': 'bytes_io_closed', 'language': 'python', 'library': 'io', 'symbol': 'BytesIO.closed', 'call_kind': 'attr', 'receiver_type': 'BytesIO', 'source_sha256': io_sha, 'binding_id': bind_id, 'ref': ref, 'parameters': [{'name': 'self', 'type': {'handle': 'bytes_io'}, 'required': True, 'mode': 'borrow', 'nullable': False, 'kind': 'positional_only', 'passing': 'receiver'}], 'output': 'boolean'}, {'name': 'bytes_io_getvalue', 'language': 'python', 'library': 'io', 'symbol': 'BytesIO.getvalue', 'call_kind': 'method', 'receiver_type': 'BytesIO', 'source_sha256': io_sha, 'binding_id': bind_id, 'ref': ref, 'parameters': [{'name': 'self', 'type': {'handle': 'bytes_io'}, 'required': True, 'mode': 'borrow', 'nullable': False, 'kind': 'positional_only', 'passing': 'receiver'}], 'output': 'bytes'}]
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / 'exports.json'
            p.write_text(json.dumps(exports), encoding='utf-8')
            h = Handler(str(p), factory_context(str(p)))
            scope = _scope()
            prep = h.prepare({'namespace': 'snakepit.resource', 'name': 'open_scope', 'payload': _scope_wire()}, None)
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            prep = h.prepare({'namespace': 'python', 'name': 'bytes_io', 'ref': ref, 'payload': {'type': 'slots', 'value': []}}, scope)
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            handle_empty = staged[0]
            self.assertEqual(handle_empty['type'], 'handle')
            self.assertEqual(handle_empty['value']['kind'], 'bytes_io')
            prep = h.prepare({'namespace': 'python', 'name': 'bytes_io', 'ref': ref, 'payload': {'type': 'slots', 'value': [['initial_bytes', {'type': 'bytes', 'value': b'abc'}]]}}, scope)
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            handle_abc = staged[0]
            prep = h.prepare({'namespace': 'python', 'name': 'bytes_io_getvalue', 'ref': ref, 'payload': {'type': 'slots', 'value': [['self', handle_abc]]}}, scope)
            res, err, _ = h.invoke(prep, 1000)
            self.assertIsNone(err)
            self.assertEqual(res, {'type': 'bytes', 'value': b'abc'})
            prep = h.prepare({'namespace': 'python', 'name': 'bytes_io_closed', 'ref': ref, 'payload': {'type': 'slots', 'value': [['self', handle_abc]]}}, scope)
            res, err, _ = h.invoke(prep, 1000)
            self.assertIsNone(err)
            self.assertEqual(res, {'type': 'boolean', 'value': False})
            prep = h.prepare({'namespace': 'python', 'name': 'bytes_io_close', 'ref': ref, 'payload': {'type': 'slots', 'value': [['self', handle_abc]]}}, scope)
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            with self.assertRaises(Refused):
                h.prepare({'namespace': 'python', 'name': 'bytes_io_closed', 'ref': ref, 'payload': {'type': 'slots', 'value': [['self', handle_abc]]}}, scope)
            raw_obj = h.objects[handle_empty['value']['id']][2]
            self.assertFalse(raw_obj.closed)
            prep = h.prepare({'namespace': 'snakepit.resource', 'name': 'close_scope', 'payload': {'type': 'null'}}, scope)
            staged = h.invoke(prep, 1000)
            h.commit(staged)
            self.assertTrue(raw_obj.closed)
            self.assertEqual(len(h.objects), 0)

    def test_guest_contract_bound_allows_receiver_method_and_attr(self):
        table = {'schema': 'snakebridge.python.exports/2', 'generation_id': '1f36df49fb1212b7860da023f4c28159e16070cf8f4e4934c76a9ebfa52d3671', 'exports': [{'operation_id': '9ff5040d1568db51f3e4b1a822cd9d83f06d7bb6f351c62301216782d9652eb5', 'interface_id': '82d6c460617f07694cc2b9d7fa54c7a82a2cb8ec2ad70a38e8cb58f0f4e6fee2', 'binding_id': '7dc96f776c8423e57a2785489a3f9c43fb6e756876d6ad9a9cac4aa4e72ec193', 'name': 'construct_export', 'kind': 'construct', 'module': 'decimal', 'path': ['Decimal'], 'receiver': False}, {'operation_id': '65bcbc6af5be80151d476c26da7daba94c8ccf1821f8ccde343b492f8baeff7a', 'interface_id': '90acc86a7172c3e74ed475ef2f6c612b024fe8a6a6710816aae7749584a14714', 'binding_id': '4814d92093ac8a0f4a2163ab87dee509ba306a58f5888be0edcb2fcd0712028b', 'name': 'method_export', 'kind': 'method', 'module': None, 'path': ['is_finite'], 'receiver': True}, {'operation_id': 'e8f130333162e16d194b8c2421d49043b8467f8f662e47017e494be59944db1b', 'interface_id': '99f81ae6e00be51e3f26a1d1c590f6cba35a3ae4e19d254cb955c5275a73476b', 'binding_id': '76a8277347f52530e1cf979175a178980b3a180d176165c985d85f7e142f1eed', 'name': 'attr_export', 'kind': 'attr', 'module': None, 'path': ['real'], 'receiver': True}]}
        g = Guest('worker', '2' * 32, trust_profile='contract_bound', export_table=table)
        scope = _scope()
        g.open_scope(scope)
        handle = g.invoke(scope, {'namespace': 'snakebridge.python/2', 'name': 'construct', 'ref': {'operation_id': '9ff5040d1568db51f3e4b1a822cd9d83f06d7bb6f351c62301216782d9652eb5', 'interface_hash': '82d6c460617f07694cc2b9d7fa54c7a82a2cb8ec2ad70a38e8cb58f0f4e6fee2'}, 'payload': {'module': 'decimal', 'path': ['Decimal'], 'args': ['12.5'], 'kwargs': {}, 'result_policy': {'mode': 'ref'}}})
        self.assertIsInstance(handle, Handle)
        self.assertEqual(g.invoke(scope, {'namespace': 'snakebridge.python/2', 'name': 'method', 'ref': {'operation_id': '65bcbc6af5be80151d476c26da7daba94c8ccf1821f8ccde343b492f8baeff7a', 'interface_hash': '90acc86a7172c3e74ed475ef2f6c612b024fe8a6a6710816aae7749584a14714'}, 'payload': {'receiver': handle, 'path': ['is_finite'], 'args': [], 'kwargs': {}, 'result_policy': {'mode': 'copy'}}}), True)
        g.close_scope(scope)

    def test_dynamic_value_roundtrip_and_bounds(self):
        from collections import namedtuple
        from snakebridge_guest.linked import ConversionLimit, dump_value, load_value, valid_type_spec
        self.assertTrue(valid_type_spec('dynamic'))
        Pair = namedtuple('Pair', ['label', 'payload'])
        sample = {'none': None, 'flag': True, 'num': -42, 'flt': 2.5, 'txt': 'héllo', 'raw': b'\x00\xff', 'ba': bytearray(b'abc'), 'tup': Pair('ok', [1, b'x'])}
        for number, size in [(True, 1), (42, 8), (1.5, 8)]:
            exact = [number, b'x' * (1048576 - size)]
            payload = dump_value(exact, 'dynamic')
            self.assertEqual(load_value(payload, 'dynamic'), exact)
            payload['value'][1]['value'] += b'x'
            with self.assertRaises(ConversionLimit):
                load_value(payload, 'dynamic')
        with self.assertRaises(ConversionLimit):
            dump_value({str(i): None for i in range(5000)}, 'dynamic')
        wire = dump_value(sample, 'dynamic')
        restored = load_value(wire, 'dynamic')
        self.assertEqual(restored, {'none': None, 'flag': True, 'num': -42, 'flt': 2.5, 'txt': 'héllo', 'raw': b'\x00\xff', 'ba': b'abc', 'tup': ['ok', [1, b'x']]})
        with self.assertRaises(ValueError):
            dump_value(object(), 'dynamic')
        with self.assertRaises(ValueError):
            dump_value(float('nan'), 'dynamic')
        with self.assertRaises(ConversionLimit):
            dump_value(2 ** 63, 'dynamic')
        with self.assertRaises(ConversionLimit):
            dump_value(b'a' * (1048576 + 1), 'dynamic')
        deep = None
        for _ in range(40):
            deep = [deep]
        with self.assertRaises(ConversionLimit):
            dump_value(deep, 'dynamic')
if __name__ == '__main__':
    unittest.main()
