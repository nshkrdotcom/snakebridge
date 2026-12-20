"""Portable wire and lease tests; these do not claim that gRPC was exercised."""
import unittest

from snakebridge_guest import Bytes, Extension, Handle, Guest
from snakebridge_channel import wire
from snakebridge_channel.lease import Lease, LeaseError


class WireTests(unittest.TestCase):
    def test_neutral_values_are_unambiguous_and_round_trip(self):
        handle = Handle("a", "e", "w", "i", "s", 0, "owner", "h", "object")
        value = {"type": "handle", "value": [None, True, 10**4095, -19, 1.25,
                 "hello", Bytes(b"\x00\xff"), Extension("python", "tuple", [1]), handle]}
        self.assertEqual(value, wire.decode_value(wire.encode_value(value)))
        self.assertEqual("map", wire.encode_value(value)["type"])
        with self.assertRaises(wire.WireError):
            wire.encode_value(10**4096)

    def test_json_bounds_are_checked_before_parsing(self):
        with self.assertRaises(wire.WireError):
            wire.decode_body(b"[" * 129 + b"0" + b"]" * 129)
        with self.assertRaises(wire.WireError):
            wire.decode_body(b'{"x":1,"x":2}')
        with self.assertRaises(wire.WireError):
            wire.decode_body(b'{"x":NaN}')
        with self.assertRaises(wire.WireError):
            wire.decode_body(b'{}', maximum=8)
        self.assertEqual({"s": "[\\\"]"}, wire.decode_body(wire.encode_body({"s": "[\\\"]"})))

    def test_complete_frame_boundary_includes_protobuf_and_grpc_headers(self):
        body = wire.encode_body({"x": "abc"})
        maximum = wire.frame_size(len(body))
        self.assertEqual(body, wire.encode_body({"x": "abc"}, maximum=maximum))
        with self.assertRaises(wire.WireError):
            wire.encode_body({"x": "abc"}, maximum=maximum - 1)
        self.assertEqual(11, wire.frame_size(2))
        self.assertEqual(138, wire.frame_size(128))

    def test_value_limits_and_duplicate_map_keys(self):
        malformed = {"type": "map", "value": [["x", {"type": "null"}], ["x", {"type": "null"}]]}
        with self.assertRaises(wire.WireError):
            wire.decode_value(malformed)
        for value in (["aa", "bb"], [1, 2, 3]):
            with self.assertRaises(wire.WireError):
                wire.decode_value(wire.encode_value(value), max_bytes=3, max_items=3)
        with self.assertRaises(wire.WireError):
            wire.decode_value({"type": "integer", "value": "01"})

    def test_request_and_outcome_preserve_trace_and_scope(self):
        request = {"request_id": "r", "attempt_id": "a", "budget_ms": 100,
            "operation": {"namespace": "test", "name": "echo", "ref": None, "payload": {"hello": Bytes(b"a")}},
            "trace": {"trace_id": "t", "span_id": "s", "parent_span_id": None, "metadata": {"key": "v"}},
            "scope": None}
        self.assertEqual(request, wire.decode_request(wire.encode_request(request)))
        outcome = dict(status="completed", request_id="r", attempt_id="a", trace=request["trace"],
                       value=Bytes(b"a"), error=None, worker={"worker_id": "w", "incarnation_id": "i"})
        self.assertEqual(outcome, wire.decode_outcome(wire.encode_outcome(outcome)))

    def test_actual_complete_frame_encoder_precedes_guest_handle_commit(self):
        guest = Guest("w", "i", trust_profile="trusted_dynamic")
        scope = dict(authority_id="a", authority_epoch="e", domain_id="w", domain_epoch="i",
                     id="s", owner_id="owner", generation=0, pool=None)
        guest.open_scope(scope)
        request = dict(request_id="r", attempt_id="a", budget_ms=1000, scope=scope,
            trace=dict(trace_id="t", span_id="s", parent_span_id=None, metadata={}),
            operation=dict(namespace="snakebridge.python/2", name="call",
                ref=None, payload=dict(module="builtins", path=["eval"],
                             args=["[object() for _ in range(30)]"], kwargs={})))
        encoded = []
        def finalize(outcome):
            encoded[:] = [wire.encode_body(dict(worker_id="w", incarnation_id="i", session_id="session",
                outcome=wire.encode_outcome(outcome)), maximum=4096)]
        outcome = guest.execute(request, finalize=finalize)
        self.assertEqual("completed", outcome["status"])
        self.assertIsNotNone(outcome["error"])
        self.assertEqual(0, guest.resource_count)
        self.assertLessEqual(wire.frame_size(len(encoded[0])), 4096)


class LeaseTests(unittest.TestCase):
    def test_exclusive_session_expires_without_resurrection(self):
        lease = Lease(ttl_ms=3000)
        sid = lease.open("client", 0.0)["session_id"]
        self.assertEqual(sid, lease.open("client", 0.0)["session_id"])
        with self.assertRaises(LeaseError):
            lease.open("other", 1.0)
        lease.renew(sid, 1.0)
        with self.assertRaises(LeaseError):
            lease.renew(sid, 4.0)
        with self.assertRaises(LeaseError):
            lease.open("client", 4.0)
        self.assertEqual(sid, lease.claim_cleanup(4.0))
        self.assertIsNone(lease.claim_cleanup(4.0))
        lease.cleanup_finished(sid, True)
        with self.assertRaises(LeaseError):
            lease.open("other", 4.1)

    def test_expiry_does_not_pretend_running_python_stopped(self):
        lease = Lease(ttl_ms=3000)
        sid = lease.open("client", 0.0)["session_id"]
        lease.begin(sid, 0.1)
        self.assertIsNone(lease.claim_cleanup(4.0))
        with self.assertRaises(LeaseError):
            lease.open("other", 4.0)
        lease.finish(sid)
        self.assertEqual(sid, lease.claim_cleanup(4.1))

    def test_renew_is_independent_of_execution_and_failed_cleanup_quarantines(self):
        lease = Lease(ttl_ms=3000)
        sid = lease.open("client", 0.0)["session_id"]
        lease.begin(sid, 0.1)
        lease.renew(sid, 2.0)
        with self.assertRaises(LeaseError):
            lease.begin(sid, 2.0)
        lease.close(sid)
        lease.finish(sid)
        self.assertEqual(sid, lease.claim_cleanup(2.1))
        lease.cleanup_finished(sid, False)
        self.assertIsNone(lease.claim_cleanup(9.0))
        with self.assertRaises(LeaseError):
            lease.open("other", 9.0)


if __name__ == "__main__":
    unittest.main()
