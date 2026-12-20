"""A public guest consumer. Uses the interpreter's standard library only."""
import concurrent.futures
from pathlib import Path
import sys
import threading
import unittest
from uuid import uuid4

sys.path[:0] = [str(Path(__file__).resolve().parent),
                str(Path(__file__).resolve().parents[3] / "core/snakebridge_runtime/priv/python")]
from snakebridge_guest.values import GuestError
from snakebridge_guest import Bytes, Extension, Guest, current_trace


def call(guest, name, args, kwargs):
    trace = dict(trace_id=uuid4().hex, span_id=uuid4().hex[:16])
    payload = dict(module="reference_guest", path=[name], args=args,
                   kwargs=Extension("python", "dict", kwargs), result_policy={"mode": "copy"})
    request = dict(operation=dict(namespace="snakebridge.python/2", name="call", ref=None, payload=payload),
                   request_id=uuid4().hex, attempt_id=uuid4().hex,
                   scope=None, trace=trace, budget_ms=5000)
    result = guest.execute(request)
    return request, result, current_trace()


class GuestContract(unittest.TestCase):
    def test_unbound_guest_never_falls_back_to_reflection(self):
        with self.assertRaises(GuestError):
            Guest(uuid4().hex, uuid4().hex)

    def test_isolated_concurrent_calls(self):
        gate = threading.Barrier(4, timeout=5)
        cases = [("describe", [], [], "omitted"), ("describe", [], [["value", None]], "none"),
                 ("echo", [Bytes(b"\x00\xff")], [], Bytes(b"\x00\xff")),
                 ("echo", ["λ"], [], "λ")]

        def invoke(case):
            guest = Guest(uuid4().hex, uuid4().hex, trust_profile="trusted_dynamic")
            gate.wait()
            return call(guest, *case[:3])

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            results = list(pool.map(invoke, cases))
        for (_, _, _, expected), (request, result, after) in zip(cases, results):
            self.assertEqual(result["status"], "completed")
            self.assertIsNone(result["error"])
            self.assertEqual(result["value"], expected)
            for key in ("trace", "request_id", "attempt_id"):
                self.assertEqual(result[key], request[key])
            self.assertIsNone(after)


if __name__ == "__main__":
    unittest.main()
