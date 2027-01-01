"""Causal boundary regressions for SDK2 staging and owned/3 conversions."""
import math
import struct
import unittest
from snakepit_guest.context import Complete, Refused, Unresolved
from snakebridge_guest.guest import Guest
from snakebridge_guest.values import GuestError
from snakebridge_guest.linked import Handler, Budget, ConversionLimit, dump_value, load_value


def scope():
    return dict(authority_id="authority", authority_epoch="epoch", domain_id="worker",
                domain_epoch="incarnation", id="scope", owner_id="owner", generation=0, pool=None)


def handler():
    result = object.__new__(Handler)
    result.scope, result.objects, result.exports = scope(), {}, {}
    result.cleanup_failed = False
    return result


def parameter(name, kind="bytes", *, required=True, passing="keyword"):
    return dict(name=name, type=kind, required=required, nullable=False, mode="copy",
                kind="positional_only" if passing == "positional" else "positional_or_keyword", passing=passing)


class FoundationBoundaries(unittest.TestCase):
    def test_binary32_matches_native_rounding_bits(self):
        for value in (1.0 + 2.0 ** -24, 1.0 + 3.0 * 2.0 ** -24, -0.0, 2.0 ** -149, 2.0 ** -150):
            native = struct.unpack("!f", struct.pack("!f", value))[0]
            wire = dump_value(value, "f32")
            self.assertEqual(struct.pack("!d", wire["value"]), struct.pack("!d", native))
            self.assertEqual(struct.pack("!d", load_value(wire, "f32")), struct.pack("!d", native))
        for value in (float("inf"), float("nan"), 1e300):
            with self.assertRaises((ValueError, OverflowError)):
                dump_value(value, "f32")

    def test_one_cumulative_input_budget_rejects_before_foreign_entry(self):
        calls = []
        h = handler()
        h._input_budget = (100, 7, 32)
        ref = dict(operation_id="a" * 64, interface_hash="b" * 64)
        row = dict(ref=ref, output="unit", parameters=[parameter("a"), parameter("b")])
        h.exports["call"] = row, lambda **kwargs: calls.append(kwargs), None
        operation = dict(namespace="python", name="call", ref=ref,
                         payload=dict(type="slots", value=[["a", dump_value(b"1234", "bytes")], ["b", dump_value(b"5678", "bytes")]]))
        with self.assertRaises(Refused):
            h.prepare(operation, None)
        # Slot names are structural. Both copied values share the eight bytes.
        h._input_budget = (100, 8, 32)
        _, (_, kwargs, _), _ = h.prepare(operation, None)
        self.assertEqual(kwargs, {"a": b"1234", "b": b"5678"})
        self.assertEqual(calls, [])
        self.assertEqual(h.objects, {})

    def test_output_map_keys_share_the_value_budget(self):
        with self.assertRaises(ConversionLimit):
            dump_value({"abcd": "x", "efgh": "y"}, {"map": "string"}, budget=Budget(100, 9, 32))
        wire = dump_value({"abcd": "x", "efgh": "y"}, {"map": "string"}, budget=Budget(100, 10, 32))
        self.assertEqual(load_value(wire, {"map": "string"}, budget=Budget(100, 10, 32)), {"abcd": "x", "efgh": "y"})

    def test_depth_and_nodes_apply_before_shadow_children(self):
        with self.assertRaises(ConversionLimit):
            dump_value([[None]], {"list": {"list": "unit"}}, budget=Budget(100, 100, 1))
        with self.assertRaises(ConversionLimit):
            dump_value([None] * 50, {"list": "unit"}, budget=Budget(50, 100, 32))

    def test_positional_omission_cannot_shift_a_later_value(self):
        h = handler()
        ref = dict(operation_id="a" * 64, interface_hash="b" * 64)
        row = dict(ref=ref, output="unit", parameters=[parameter("a", "i64", required=False, passing="positional"),
                  parameter("b", "i64", required=False, passing="positional")])
        effects = []
        h.exports["call"] = row, lambda *args: effects.append(args), None
        operation = dict(namespace="python", name="call", ref=ref,
                         payload=dict(type="slots", value=[["b", dump_value(2, "i64")]]))
        with self.assertRaises(Refused):
            h.prepare(operation, None)
        self.assertEqual(effects, [])
        row["parameters"][1] = parameter("b", "i64", required=False)
        prepared = h.prepare(operation, None)
        self.assertEqual(prepared[1][0:2], ([], {"b": 2}))

    def test_ordinary_false_finalizer_return_is_success(self):
        effects = []
        class Item:
            def close(self):
                effects.append("closed")
                return False
        h = handler()
        h.objects["old"] = ({"id": "old"}, "item", Item(), "close")
        first = h.close_all()
        self.assertIsInstance(first, Complete)
        self.assertIs(first, h.close_all())
        self.assertEqual(effects, ["closed"])
        self.assertEqual(h.objects, {})

    def test_invalid_owned_result_has_exact_abort_owner(self):
        effects = []
        class Expected: pass
        class Actual:
            def close(self):
                effects.append("close")
                raise RuntimeError("finalizer cut")
        h = handler()
        row = dict(parameters=[], output={"handle": "item"}, call_kind="construct", finalizer="close")
        staged = h.invoke(((row, Actual, Expected), ([], {}, []), h.scope), 100)
        self.assertEqual(staged[1]["code"], "invalid_foreign_result")
        self.assertEqual(h.objects, {})
        receipt = h.abort(staged)
        self.assertIsInstance(receipt, Unresolved)
        self.assertIs(receipt, h.abort(staged))
        self.assertEqual(len(h.objects), 1)
        self.assertEqual(effects, ["close"])
        self.assertIsInstance(h.close_all(), Unresolved)
        self.assertEqual(effects, ["close"])

    def test_reflection_bad_release_is_a_pre_effect_refusal(self):
        guest = Guest("worker", "incarnation", trust_profile="trusted_dynamic")
        s = scope()
        guest.open_scope(s)
        original = guest.encode(s, object())
        operation = dict(namespace="snakepit.resource", name="release", ref=None,
                         payload=dict(scope=s, handles=[original, original]))
        staged = guest.stage_operation(operation, s, 100)
        self.assertEqual(staged.outcome["status"], "rejected")
        self.assertEqual(staged.outcome["error"]["code"], "duplicate_handle")
        receipt = guest.abort(staged)
        self.assertIsInstance(receipt, Complete)
        self.assertIs(receipt, guest.abort(staged))
        self.assertEqual(guest.resource_count, 1)
        self.assertIsNotNone(guest.decode(s, original))

    def test_reflection_completed_abort_receipt_is_cached(self):
        guest = Guest("worker", "incarnation", trust_profile="trusted_dynamic")
        staged = guest.stage_operation({}, None, 100)
        receipt = guest.abort(staged)
        self.assertIsInstance(receipt, Complete)
        guest.cleanup_failed = True
        self.assertIs(guest.abort(staged), receipt)
        self.assertIsInstance(guest.close_all(), Unresolved)

    def test_negotiated_release_batch_refuses_before_revoking_any_alias(self):
        guest = Guest("worker", "incarnation", trust_profile="trusted_dynamic", release_batch_limit=1)
        s = scope()
        guest.open_scope(s)
        first, second = guest.encode(s, object()), guest.encode(s, object())
        staged = guest.stage_operation(dict(namespace="snakepit.resource", name="release", ref=None,
            payload=dict(scope=s, handles=[first, second])), s, 100)
        self.assertEqual(staged.outcome["status"], "rejected")
        self.assertIsInstance(guest.abort(staged), Complete)
        self.assertEqual(guest.resource_count, 2)
        self.assertIsNotNone(guest.decode(s, first))
        self.assertIsNotNone(guest.decode(s, second))
        one = guest.stage_operation(dict(namespace="snakepit.resource", name="release", ref=None,
            payload=dict(scope=s, handles=[first])), s, 100)
        self.assertEqual(one.outcome["status"], "completed")
        guest.commit(one)
        self.assertEqual(guest.resource_count, 1)
        with self.assertRaises(GuestError):
            guest.decode(s, first)
        self.assertIsNotNone(guest.decode(s, second))

    def test_reflection_table_rejects_extra_fields_and_receiver_drift_at_construction(self):
        row = dict(name="root", operation_id="a" * 64, interface_id="b" * 64,
                   binding_id="c" * 64, kind="call", module="math", path=["sqrt"], receiver=False)
        table = dict(schema="snakebridge.python.exports/2", generation_id="d" * 64, exports=[row])
        self.assertIsInstance(Guest("worker", "incarnation", export_table=table).close_all(), Complete)
        for bad in (dict(row, factory="unapproved"), dict(row, receiver=True), dict(row, interface_id="name")):
            with self.assertRaises(GuestError):
                Guest("worker", "incarnation", export_table=dict(table, exports=[bad]))


if __name__ == "__main__":
    unittest.main()
