"""Guest resource and Python semantic contracts."""
import dataclasses
import importlib.util
import pathlib
import sys
import unittest

GUEST_ROOT = pathlib.Path(__file__).resolve().parents[4] / "python" / "src"
sys.path.insert(0, str(GUEST_ROOT))
SPEC = importlib.util.find_spec("snakebridge_guest")
if not SPEC or pathlib.Path(SPEC.origin).resolve() != GUEST_ROOT / "snakebridge_guest" / "__init__.py":
    raise ImportError("expected the checkout's semantic guest")
from snakebridge_guest import Guest, GuestError, Handle, Extension, Bytes, validate
from snakebridge_guest import linked


class LinkedTests(unittest.TestCase):
    def test_reject_before_publication(self):
        for tag, value in [("list", ""), ("list", {}), ("unknown", 0),
                           ("integer", str(2**63)), ("float", float("inf"))]:
            with self.assertRaises(ValueError):
                linked.load_value(dict(type=tag, value=value), {"list": {"list":"i64"}, "integer":"i64", "float":"f64"}.get(tag,"unit"))
        handler = linked.Handler.__new__(linked.Handler)
        handler.cleanup_failed = False
        handler.scope = None
        handler.objects = {}
        op = dict(name="open_scope", payload=dict(type="map", value=[]))
        with self.assertRaises(ValueError):
            handler.invoke((None, op, None), 5000)
        self.assertIsNone(handler.scope)
        for obj in (b"copy", [1, 2]):
            handler.abort((None, None, ("put", (({"id": "a"}, "buffer", obj, None), []))))
            self.assertFalse(handler.objects)


class Fixture:
    events = []

    @staticmethod
    def echo(value="omitted", **kwargs):
        return [value, kwargs]

    @staticmethod
    def new_object():
        return Fixture()

    def add(self, value):
        return value + 1

    @staticmethod
    def static_self(self):
        return self

    @staticmethod
    async def asynchronous():
        Fixture.events.append("executed")
        return 42

    @staticmethod
    def explode():
        raise ValueError("fixture failure")


class GuestTests(unittest.TestCase):
    def setUp(self):
        self.guest = Guest("worker-1", "incarnation-1", capacity=4, trust_profile="trusted_dynamic")
        self.scope = {
            "authority_id": "authority-1", "authority_epoch": "epoch-1",
            "domain_id": "worker-1", "domain_epoch": "incarnation-1",
            "id": "scope-1", "owner_id": "owner-1", "generation": 0, "pool": None,
        }
        self.guest.open_scope(self.scope)

    def operation(self, name, args=None, kwargs=None, **descriptor):
        payload = {"module": __name__, "path": ["Fixture", name],
                   "args": args or [], "kwargs": kwargs or {}}
        payload.update(descriptor)
        return {"namespace": "snakebridge.python/2", "name": "call", "ref": None, "payload": payload}

    def invoke(self, operation, scope=None):
        return self.guest.invoke(scope or self.scope, operation)

    def test_none_and_omission_are_distinct(self):
        self.assertEqual(self.invoke(self.operation("echo")), ["omitted", Extension("python", "dict", [])])
        self.assertEqual(self.invoke(self.operation("echo", [None], {"timeout": 4})),
                         [None, Extension("python", "dict", [["timeout", 4]])])

    def test_static_parameter_named_self_is_not_removed(self):
        self.assertEqual(self.invoke(self.operation("static_self", [17])), 17)

    def test_handle_use_and_stale_incarnation_rejection(self):
        handle = self.invoke(self.operation("new_object"))
        self.assertIsInstance(handle, Handle)
        operation = {"namespace": "snakebridge.python/2", "name": "method",
                     "ref": None, "payload": {"receiver": handle, "path": ["add"], "args": [4], "kwargs": {}}}
        self.assertEqual(self.invoke(operation), 5)
        stale = dataclasses.replace(handle, domain_epoch="incarnation-old")
        operation["payload"]["receiver"] = stale
        with self.assertRaisesRegex(GuestError, "stale_handle"):
            self.invoke(operation)

    def test_resource_capacity_rollback_preserves_existing_handle(self):
        first = self.guest.encode(self.scope, object())
        with self.assertRaisesRegex(GuestError, "resource_limit"):
            self.guest.encode(self.scope, [object(), object(), object(), object()])
        self.assertEqual(self.guest.resource_count, 1)
        self.assertIsNotNone(self.guest.decode(self.scope, first))

    def test_nested_invalid_handle_is_rejected_before_hash_side_effect(self):
        class HashEffect:
            def __hash__(self):
                Fixture.events.append("hash")
                return 1
        valid = self.guest.encode(self.scope, HashEffect())
        stale = dataclasses.replace(valid, id="missing")
        value = Extension("python", "dict", [[valid, 1], [stale, 2]])
        Fixture.events.clear()
        with self.assertRaisesRegex(GuestError, "stale_handle"):
            self.guest.decode(self.scope, value)
        self.assertEqual(Fixture.events, [])

    def test_scope_close_is_exact_and_exhausted_iterators_leave_table(self):
        nested = dict(self.scope, id="scope-1:child")
        self.guest.open_scope(nested)
        self.guest.encode(nested, object())
        cursor = self.guest.encode(self.scope, iter([3]))
        self.assertEqual(self.guest.next(self.scope, cursor), {"state": "item", "value": 3})
        self.assertEqual(self.guest.next(self.scope, cursor), {"state": "done", "value": None})
        self.assertEqual(self.guest.resource_count, 1)
        self.guest.close_scope(self.scope)
        self.assertEqual(self.guest.resource_count, 1)

    def test_scope_owner_and_generation_cannot_be_replaced(self):
        with self.assertRaisesRegex(GuestError, "scope_conflict"):
            self.guest.open_scope(dict(self.scope, owner_id="intruder"))
        with self.assertRaisesRegex(GuestError, "stale_scope"):
            self.guest.encode(dict(self.scope, generation=1), object())

    def test_completed_python_exception_keeps_request_and_trace_identity(self):
        request = {
            "request_id": "request-1", "attempt_id": "attempt-1", "budget_ms": 1000,
            "scope": self.scope,
            "trace": {"trace_id": "trace-1", "span_id": "span-1", "parent_span_id": None,
                      "metadata": {"correlation_id": "correlation-1"}},
            "operation": self.operation("explode"),
        }
        outcome = self.guest.execute(request)
        self.assertEqual(outcome["status"], "completed")
        self.assertEqual(outcome["error"]["code"], "python_exception")
        self.assertEqual(outcome["request_id"], "request-1")
        self.assertEqual(outcome["trace"], request["trace"])
        self.assertEqual(outcome["attempt_id"], "attempt-1")

    def test_bytes_tuple_and_reserved_map_keys_are_data(self):
        encoded = self.guest.encode(self.scope, (b"\x00\xff", {"type": "handle", "route": 3}))
        self.assertIsInstance(encoded, Extension)
        self.assertEqual(self.guest.decode(self.scope, encoded),
                         (b"\x00\xff", {"type": "handle", "route": 3}))

    def test_session_close_reclaims_all_scopes_before_another_client_can_own_them(self):
        self.guest.encode(self.scope, object())
        self.assertTrue(callable(getattr(self.guest, "close_all", None)),
                        "session cleanup must be an explicit guest operation")
        self.guest.close_all()
        self.assertEqual(self.guest.resource_count, 0)
        with self.assertRaisesRegex(GuestError, "stale_scope"):
            self.guest.encode(self.scope, object())

    def test_owner_down_cleanup_accepts_reason_and_keeps_original_trace(self):
        self.guest.encode(self.scope, object())
        request = {
            "request_id": "cleanup-1", "attempt_id": "cleanup-attempt-1", "budget_ms": 1000,
            "scope": self.scope,
            "trace": {"trace_id": "opening-trace", "span_id": "opening-span",
                      "parent_span_id": None, "metadata": {"correlation_id": "scope-origin"}},
            "operation": {"namespace": "snakepit.resource", "name": "close_scope",
                          "ref": None, "payload": {"scope": self.scope, "reason": "owner_down"}},
        }
        outcome = self.guest.execute(request)
        self.assertEqual(outcome["status"], "completed")
        self.assertIsNone(outcome["error"])
        self.assertEqual(outcome["trace"], request["trace"])
        self.assertEqual(self.guest.resource_count, 0)

    def test_value_budget_counts_all_scalar_bytes_and_map_keys(self):
        with self.assertRaisesRegex(GuestError, "value_limit"):
            validate(["1234", "5678"], max_bytes=7)
        with self.assertRaisesRegex(GuestError, "value_limit"):
            validate({"key": 1}, max_items=2)

    def test_complete_reply_failure_does_not_publish_new_handles(self):
        request = {
            "request_id": "request-finalize", "attempt_id": "attempt-finalize", "budget_ms": 1000,
            "scope": self.scope,
            "trace": {"trace_id": "trace-1", "span_id": "span-1", "parent_span_id": None, "metadata": {}},
            "operation": self.operation("new_object"),
        }
        def finalize(outcome):
            if outcome["error"] is None:
                raise ValueError("complete frame too large")
        outcome = self.guest.execute(request, finalize=finalize)
        self.assertEqual(outcome["status"], "completed")
        self.assertEqual(outcome["error"]["code"], "reply_encoding_failed")
        self.assertEqual(self.guest.resource_count, 0)


    def request(self, operation, scope=None):
        return {"request_id": "request-contract", "attempt_id": "attempt-contract",
                "budget_ms": 1000, "scope": scope,
                "trace": {"trace_id": "trace", "span_id": "span", "parent_span_id": None, "metadata": {}},
                "operation": operation}

    def test_awaitable_refused_without_executing_or_exporting(self):
        Fixture.events.clear()
        outcome = self.guest.execute(self.request(self.operation("asynchronous"), self.scope))
        self.assertEqual(outcome["status"], "completed")
        self.assertEqual(outcome["error"]["code"], "unsupported_awaitable")
        self.assertEqual(Fixture.events, [])
        self.assertEqual(self.guest.resource_count, 0)

    def test_strict_copy_ref_and_materialization(self):
        outcome = self.guest.execute(self.request(self.operation("new_object", result_policy={"mode": "strict_copy"}), self.scope))
        self.assertEqual(outcome["error"]["code"], "non_copyable_value")
        self.assertEqual(self.guest.resource_count, 0)
        ref = self.invoke(self.operation("echo", [5], result_policy={"mode": "ref"}))
        self.assertIsInstance(ref, Handle)
        op = {"namespace": "snakebridge.python/2", "name": "materialize", "ref": None, "payload": {
            "receiver": ref, "args": [], "kwargs": {}, "result_policy": {"mode": "strict_copy"}}}
        self.assertEqual(self.invoke(op), [5, Extension("python", "dict", [])])
        self.assertEqual(self.guest.resource_count, 1)

    def test_cursor_value_failure_invalidates_instead_of_skipping(self):
        cursor = self.guest.encode(self.scope, iter(["x" * 1_048_577, 42]))
        op = {"namespace": "snakebridge.python/2", "name": "next", "ref": None, "payload": {"receiver": cursor, "args": [], "kwargs": {}}}
        outcome = self.guest.execute(self.request(op, self.scope))
        self.assertEqual(outcome["error"]["code"], "cursor_item_encoding_failed")
        self.assertTrue(outcome["error"]["details"]["advanced"])
        self.assertTrue(outcome["error"]["details"]["cursor_invalidated"])
        with self.assertRaisesRegex(GuestError, "stale_handle"):
            self.guest.next(self.scope, cursor)

    def test_cursor_frame_failure_invalidates_before_publication(self):
        cursor = self.guest.encode(self.scope, iter([1, 2]))
        op = {"namespace": "snakebridge.python/2", "name": "next", "ref": None, "payload": {"receiver": cursor, "args": [], "kwargs": {}}}
        def finalize(outcome):
            if outcome["error"] is None:
                raise ValueError("response frame too large")
        outcome = self.guest.execute(self.request(op, self.scope), finalize=finalize)
        self.assertEqual(outcome["error"]["code"], "cursor_item_encoding_failed")
        self.assertEqual(self.guest.resource_count, 0)
        with self.assertRaisesRegex(GuestError, "stale_handle"):
            self.guest.next(self.scope, cursor)

    def test_named_service_refuses_reflection_and_resources(self):
        class Adapter:
            def namespaces(self):
                return ("app.echo/1",)
            def prepare(self, name, payload):
                if name != "echo":
                    raise GuestError("unknown_operation")
                return payload
            def invoke(self, prepared):
                return prepared
        guest = Guest("worker-1", "incarnation-1", trust_profile="constrained_service", adapters=[Adapter()])
        reflected = guest.execute(self.request(self.operation("new_object")))
        self.assertEqual(reflected["status"], "rejected")
        self.assertEqual(reflected["error"]["code"], "capability_unsupported")
        scope_open = guest.execute(self.request({"namespace": "snakepit.resource", "name": "open_scope", "ref": None, "payload": {"scope": self.scope}}))
        self.assertEqual(scope_open["status"], "rejected")
        reply = guest.execute(self.request({"namespace": "app.echo/1", "name": "echo", "ref": None, "payload": {"hello": 1}}))
        self.assertEqual(reply["value"], Extension("python", "dict", [["hello", 1]]))
        self.assertEqual(guest.resource_count, 0)
        self.assertNotIn("snakebridge.python/2", guest.capabilities["operations"])


if __name__ == "__main__":
    unittest.main()
