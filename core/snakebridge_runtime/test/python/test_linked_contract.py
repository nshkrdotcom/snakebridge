"""Failure, ownership and publication contracts of the actual linked handler."""
import dataclasses
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest.mock import patch
ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / 'python' / 'src'))
from snakebridge_guest import Bytes, Extension, Guest, GuestError, validate
from snakebridge_guest import linked
from snakebridge_guest.values import identifier

def scope():
    return dict(authority_id='authority', authority_epoch='epoch', domain_id='worker', domain_epoch='incarnation', id='scope', owner_id='owner', generation=0, pool=None)

def handler():
    h = linked.Handler.__new__(linked.Handler)
    h.cleanup_failed = False
    h.scope, h.objects, h.exports = (scope(), {}, {})
    return h

def value_handle(h, key):
    fields = {k: h.scope[k] for k in ('authority_id', 'authority_epoch', 'domain_id', 'domain_epoch', 'owner_id')}
    fields.update(id=key, kind='buffer', scope_id=h.scope['id'], scope_generation=h.scope['generation'])
    h.objects[key] = (fields, 'buffer', b'buffer', None)
    return dict(type='handle', value=fields)
from snakepit_guest.context import SessionContext, LIMITS, Complete, Unresolved, Refused

def factory_context(path):
    import hashlib
    from pathlib import Path
    return SessionContext(dict(worker_id='worker', authority_id='auth', authority_epoch='1' * 32, domain_epoch='2' * 32, session_id='4' * 32, incarnation_id='2' * 32, custody_ref=None), hashlib.sha256(Path(path).read_bytes()).hexdigest(), 'e' * 64, 3, 4, 'contract_bound', dict(kind='local_host', subject='host', tenant=None, delegation_id=None), dict(copied=True, serial=True, scoped_buffer=True), dict(LIMITS))

class LinkedFailureTests(unittest.TestCase):

    def call(self, h, function, output='i64'):
        return h.invoke((({'parameters': [{'type': 'i64'}], 'output': output}, function, None), ([1], {}, []), h.scope), 1000)

    def test_foreign_message_type_and_followup_are_preserved(self):
        h = handler()

        def failing(_):
            raise ValueError('actual failure λ')
        value, error, staged = self.call(h, failing)
        self.assertEqual(value, {'type': 'null'})
        self.assertEqual(error, {'code': 'foreign_error', 'message': 'actual failure λ', 'details': {'type': 'map', 'value': [['type', {'type': 'string', 'value': 'ValueError'}]]}})
        self.assertIsNone(staged)
        self.assertEqual(self.call(h, lambda _: 7), ({'type': 'integer', 'value': '7'}, None, None))
        self.assertEqual(h.objects, {})

    def test_exception_text_is_bounded_valid_utf8_even_for_broken_hooks(self):

        class BrokenError(Exception):

            def __str__(self):
                raise RuntimeError('cannot format')
        for error in [ValueError('λ' * 5000), ValueError('\ud800'), BrokenError()]:

            def failing(_, error=error):
                raise error
            _, result, staged = self.call(handler(), failing)
            self.assertEqual(result['code'], 'foreign_error')
            self.assertLessEqual(len(result['message'].encode('utf-8')), 4096)
            self.assertTrue(result['message'])
            self.assertIsNone(staged)

    def test_only_declared_copy_limits_are_recoverable_and_never_publish_resources(self):
        for output, bad in [('i64', 'bad'), ('f64', float('inf')), ('f64', float('nan')), ('string', '\ud800'), ('bytes', b'x' * 1048577), ({'list': 'i64'}, [1] * 10000), ({'handle': 'buffer'}, None), ({'handle': 'buffer'}, object()), ({'handle': 'buffer'}, memoryview(b'bad')), ({'handle': 'buffer'}, 42)]:
            with self.subTest(output=output, bad_type=type(bad).__name__):
                h = handler()
                value, error, staged = self.call(h, lambda _, bad=bad: bad, output)
                self.assertEqual(value, {'type': 'null'})
                self.assertEqual(error['code'], 'foreign_error' if output in ('bytes', {'list': 'i64'}) else 'invalid_foreign_result')
                if isinstance(output, dict) and "handle" in output:
                    self.assertIsNotNone(staged)
                    self.assertIsInstance(h.abort(h._active), Complete)
                else:
                    self.assertIsNone(staged)
                self.assertEqual(h.objects, {})

    def test_retained_buffer_is_committed_only_after_caller_requests_commit(self):
        for buffer in (b'bytes', bytearray(b'mutable'), b''):
            h = handler()
            result = self.call(h, lambda _: buffer, {'handle': 'buffer'})
            self.assertEqual(result[0]['type'], 'handle')
            self.assertEqual(h.objects, {})
            h.abort(result)
            self.assertEqual(h.objects, {})
            result = self.call(h, lambda _: buffer, {'handle': 'buffer'})
            h.commit(result)
            self.assertIs(h.resolve_handle(result[0]['value']), buffer)

    def test_handle_input_does_not_publish_or_consume_the_original_buffer(self):
        h = handler()
        tagged = value_handle(h, 'original')
        reference = dict(operation_id='operation', interface_hash='interface')
        h.exports['size'] = ({'output': 'i64', 'ref': reference, 'parameters': [dict(name='value', type={'handle': 'buffer'}, required=True, nullable=False, mode='borrow', kind='positional_only', passing='positional')]}, len, None)
        operation = dict(namespace='python', name='size', ref=reference, payload=dict(type='slots', value=[['value', tagged]]))
        for _ in range(2):
            prepared = h.prepare(operation, h.scope)
            result = h.invoke(prepared, 1000)
            self.assertEqual(result, ({'type': 'integer', 'value': '6'}, None, None))
            h.commit(result)
            self.assertEqual(h.resolve_handle(tagged['value']), b'buffer')
            self.assertEqual(len(h.objects), 1)

    def test_process_control_exception_is_not_an_ordinary_foreign_error(self):

        def exiting(_):
            raise SystemExit(4)
        with self.assertRaises(SystemExit):
            self.call(handler(), exiting)

    def test_static_rows_and_interpreter_identity_are_verified(self):
        row = dict(parameters=[dict(name='value', type={'handle': 'buffer'}, required=True, nullable=False, mode='borrow', kind='positional_only', passing='positional')], name='bad', language='python', library='no_such_module', call_kind='invalid', symbol='bad', output={'handle': 'buffer'}, source_sha256='a' * 64, binding_id='b' * 64, ref=dict(operation_id='c' * 64, interface_hash='d' * 64))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory, 'exports.json')
            path.write_text(json.dumps([row]))
            with self.assertRaisesRegex(ValueError, 'call kind|policy|export'):
                linked.Handler(path, factory_context(path))
            base, launcher = (Path(directory, 'base.exe'), Path(directory, 'launcher.exe'))
            base.write_bytes(b'interpreter')
            launcher.write_bytes(b'redirector')
            row.update(name='retain', library='builtins', call_kind='call', symbol='bytearray', parameters=[dict(name='value', type='bytes', required=True, nullable=False, mode='copy', kind='positional_only', passing='positional')], source_sha256=linked.file_digest(base))
            path.write_text(json.dumps([row]))
            with patch.object(sys, 'platform', 'win32'), patch.object(sys, 'executable', str(launcher)), patch.object(sys, '_base_executable', str(base)):
                h = linked.Handler(path, factory_context(path))
                self.assertIs(h.exports['retain'][1], bytearray)
                base.write_bytes(b'changed interpreter')
                with self.assertRaisesRegex(ValueError, 'changed library'):
                    linked.Handler(path, factory_context(path))

class LinkedReleaseTests(unittest.TestCase):

    def release(self, h, items):
        operation = dict(namespace='snakepit.resource', name='release', payload=dict(type='list', value=items))
        return h.invoke((None, operation, h.scope), 1000)

    def test_release_finishes_before_receipt_and_cannot_be_undone(self):
        for count in (0, 1, 2, 32):
            with self.subTest(count=count):
                h = handler()
                items = [value_handle(h, str(i)) for i in range(count)]
                staged = self.release(h, items)
                self.assertEqual(staged[:2], ({'type': 'null'}, None))
                self.assertFalse(h.objects)
                h.abort(staged)
                self.assertFalse(h.objects)
                h.commit(staged)
                self.assertEqual(h.objects, {})

    def test_validate_all_handles_before_mutation(self):
        h = handler()
        first, second = (value_handle(h, 'first'), value_handle(h, 'second'))
        wrong = {'type': 'handle', 'value': dict(second['value'], id='missing')}
        stale = {'type': 'handle', 'value': dict(second['value'], owner_id='intruder')}
        for items in ([first, first], [first, wrong], [first, stale], [first] * 33):
            with self.subTest(items=len(items)):
                with self.assertRaises(Refused):
                    self.release(h, items)
                self.assertEqual(set(h.objects), {'first', 'second'})
                self.assertEqual(h.resolve_handle(first['value']), b'buffer')

class GeneralBoundaryTests(unittest.TestCase):

    def test_unicode_identifiers_are_total_and_text_rejection_is_typed(self):
        self.assertFalse(identifier('\ud800'))
        for value in ['\ud800', {'\ud800': None}, Extension('\ud800', 'x', None)]:
            with self.assertRaises(GuestError):
                validate(value)
        validate(Bytes(b'\xff'))

    def test_general_release_preflights_inventory_and_duplicate_ids(self):
        guest = Guest('worker', 'incarnation', trust_profile='trusted_dynamic')
        s = scope()
        guest.open_scope(s)
        first = guest.encode(s, object())
        missing = dataclasses.replace(first, id='missing')
        for handles in ([first, missing], [first, first]):
            with self.assertRaises(GuestError):
                guest._resource(guest._prepare_resource({'name': 'release', 'payload': {'scope': s, 'handles': handles}}))
            self.assertEqual(guest.resource_count, 1)
            self.assertIsNotNone(guest.decode(s, first))

    def test_general_process_control_does_not_fabricate_terminal_result(self):
        guest = Guest('worker', 'incarnation', trust_profile='trusted_dynamic')
        module = types.ModuleType('linked_exit_fixture')

        def halt():
            raise SystemExit(3)
        module.halt = halt
        sys.modules[module.__name__] = module
        try:
            request = dict(request_id='request', attempt_id='attempt', budget_ms=1000, scope=None, trace=dict(trace_id='trace', span_id='span'), operation=dict(namespace='snakebridge.python/2', name='call', ref=None, payload=dict(module=module.__name__, path=['halt'], args=[], kwargs={})))
            with self.assertRaises(SystemExit):
                guest.execute(request)
        finally:
            del sys.modules[module.__name__]
if __name__ == '__main__':
    unittest.main()
