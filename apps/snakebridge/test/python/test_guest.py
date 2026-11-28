import importlib.util
import types
import unittest


class GuestTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(importlib.util.find_spec("snakebridge_guest.adapter"),
                             "Python observation / execution adapter is missing")
        from snakebridge_guest.adapter import Guest
        from snakepit_guest import Route
        self.guest = Guest(Route("local", "math", "epoch", "slot", "generation"), capacity=4)

    def test_null_distinguishable_from_missing_and_descriptor_binding(self):
        from snakebridge_guest.observe import observe
        mod = types.ModuleType("fixture")
        mod.null_value = None
        self.assertEqual(observe(mod, "null_value")["kind"], "constant")
        self.assertEqual(observe(mod, "missing")["status"], "missing")
        class Sample:
            @staticmethod
            def f(self, x): pass
            def g(receiver, x): pass
        self.assertEqual([p["name"] for p in observe(Sample, "f")["parameters"]], ["self", "x"])
        self.assertEqual([p["name"] for p in observe(Sample, "g")["parameters"]], ["x"])

    def test_cap_rolls_back_whole_result_and_preserves_existing_handle(self):
        from snakebridge_guest.adapter import GuestError
        original = object()
        handle = self.guest.encode("a", original)
        with self.assertRaisesRegex(GuestError, "resource_limit"):
            self.guest.encode("a", [object() for _ in range(4)])
        self.assertIs(self.guest.decode("a", handle), original)
        self.assertEqual(self.guest.count("a"), 1)

    def test_exact_scopes_release_and_independent_ids(self):
        from snakebridge_guest.adapter import GuestError
        a = self.guest.encode("scope", object())
        b = self.guest.encode("scope:child", object())
        self.assertNotEqual(a, b)
        self.assertEqual(self.guest.close_scope("scope"), 1)
        self.assertEqual(self.guest.count("scope:child"), 1)
        with self.assertRaisesRegex(GuestError, "absent"):
            self.guest.decode("scope", a)
        with self.assertRaisesRegex(GuestError, "scope_mismatch"):
            self.guest.decode("scope", b)

    def test_aliases_and_hash_containers_are_resolved_before_hashing(self):
        leaf = object()
        value = {"pairs": {leaf: (leaf,)}, "set": {leaf}, "__type__": "tuple", "bytes": b"x"}
        from snakepit_guest import decode, encode
        wire = encode(self.guest.encode("a", value))
        self.assertEqual(wire["t"], "map")
        copied = self.guest.decode("a", decode(wire))
        self.assertEqual(copied, value)
        self.assertIs(next(iter(copied["set"])), leaf)
        self.assertEqual(self.guest.count("a"), 1)

    def test_closed_and_exhausted_iterators_leave_registry(self):
        from snakebridge_guest.adapter import GuestError
        def items():
            yield 1
            raise ValueError("guest error")
        ref = self.guest.encode("a", iter([2]))
        self.assertEqual(self.guest.next("a", ref), ("item", 2))
        self.assertEqual(self.guest.next("a", ref), ("done", None))
        self.assertEqual(self.guest.count("a"), 0)
        ref = self.guest.encode("a", items())
        self.assertEqual(self.guest.next("a", ref), ("item", 1))
        with self.assertRaisesRegex(ValueError, "guest error"):
            self.guest.next("a", ref)
        self.assertEqual(self.guest.count("a"), 0)
        with self.assertRaisesRegex(GuestError, "absent"):
            self.guest.next("a", ref)

    def test_sdk_wire_validation_precedes_resource_commit(self):
        # The invalid integer sits after a pending reference in the same result.
        with self.assertRaises((ValueError, TypeError)):
            self.guest.encode("a", [object(), 1 << 300])
        self.assertEqual(self.guest.count("a"), 0)

    def test_failed_finalization_retains_the_cleanup_obligation(self):
        class BrokenIterator:
            def __iter__(self): return self
            def __next__(self): raise StopIteration
            def close(self): raise ValueError("close failed")
        handle = self.guest.encode("a", BrokenIterator())
        with self.assertRaisesRegex(ValueError, "close failed"):
            self.guest.next("a", handle)
        self.assertEqual(self.guest.count("a"), 1)

    def test_real_class_construction_method_and_release(self):
        handle = self.guest.invoke("a", "construct",
                                   {"target": ["collections", "Counter"], "args": [["egg", "egg"]], "kwargs": {}})
        self.assertEqual(self.guest.invoke("a", "method",
                         {"target": [handle, "total"], "args": [], "kwargs": {}}), 2)
        self.assertEqual(self.guest.invoke("a", "release",
                         {"target": handle, "args": [], "kwargs": {}}), "released")
        self.assertEqual(self.guest.invoke("a", "release",
                         {"target": handle, "args": [], "kwargs": {}}), "absent")

    def test_cursor_result_conversion_failure_finalizes_cursor(self):
        closed = []
        def over_limit():
            try:
                yield 1 << 300
            finally:
                closed.append(True)
        ref = self.guest.encode("a", over_limit())
        with self.assertRaises(ValueError):
            self.guest.next("a", ref)
        self.assertEqual(closed, [True])
        self.assertEqual(self.guest.count("a"), 0)

    def test_cursor_transaction_validates_the_entire_item_receipt(self):
        items = [object()] + [None] * 1019
        cursor = self.guest.encode("a", iter([items]))
        with self.assertRaises(ValueError):
            self.guest.invoke("a", "next", {"target": cursor, "args": [], "kwargs": {}})
        # The cursor is terminal after failed conversion. No provisional item
        # handle remains registered when the complete receipt cannot be sent.
        self.assertEqual(self.guest.count("a"), 0)

    def test_unsupported_extension_and_stale_worker_fail(self):
        from snakepit_guest import Extension, Handle, Route
        from snakebridge_guest.adapter import GuestError
        with self.assertRaisesRegex(GuestError, "unsupported_extension"):
            self.guest.decode("a", Extension("python.tuple", 2, ["x"]))
        ref = self.guest.encode("a", object())
        old = Handle(Route("local", "math", "epoch", "slot", "previous"), ref.scope_id, ref.id, ref.kind)
        with self.assertRaisesRegex(GuestError, "scope_mismatch"):
            self.guest.decode("a", old)

    def test_invalid_nested_handle_fails_before_receiver_attribute_lookup(self):
        from snakebridge_guest.adapter import GuestError
        looked_up = []
        class Receiver:
            @property
            def operation(self):
                looked_up.append(True)
                return lambda arg: arg
        receiver = self.guest.encode("a", Receiver())
        foreign = self.guest.encode("b", object())
        with self.assertRaisesRegex(GuestError, "scope_mismatch"):
            self.guest.invoke("a", "method", {"target": [receiver, "operation"],
                              "args": [{"nested": [foreign]}], "kwargs": {}})
        self.assertEqual(looked_up, [])

    def test_all_handles_preflight_before_hashing_any_object(self):
        from snakepit_guest import Extension
        from snakebridge_guest.adapter import GuestError
        calls = []
        class Key:
            def __hash__(self):
                calls.append("hash")
                return 17
        good = self.guest.encode("a", Key())
        released = self.guest.encode("a", object())
        self.guest.release("a", released)
        value = [Extension("python.set", 1, [good]), [released]]
        with self.assertRaisesRegex(GuestError, "absent"):
            self.guest.invoke("a", "call", {"target": ["builtins", "list"],
                              "args": [value], "kwargs": {}})
        self.assertEqual(calls, [])

    def test_single_cursor_owner_across_results_and_scopes(self):
        from snakebridge_guest.adapter import GuestError
        cursor = (value for value in [1, 2])
        a = self.guest.encode("a", cursor)
        self.assertEqual(self.guest.encode("a", cursor), a)
        with self.assertRaisesRegex(GuestError, "cursor_owned"):
            self.guest.encode("b", cursor)
        self.assertEqual(self.guest.close_scope("b"), 0)
        self.assertEqual(self.guest.next("a", a), ("item", 1))
        self.assertEqual(self.guest.next("a", a), ("item", 2))

    def test_python_call_and_literal_kwargs(self):
        self.assertEqual(self.guest.invoke("a", "call", {"target": ["builtins", "dict"],
                         "args": [], "kwargs": {"__runtime__": None, "timeout": 3}}),
                         {"__runtime__": None, "timeout": 3})


if __name__ == "__main__":
    unittest.main()
