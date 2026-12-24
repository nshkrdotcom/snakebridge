"""Bounded encoding witnesses against the production offline encoder."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

PATH = Path(__file__).resolve().parents[2] / "priv/python/snakebridge_observe/etf.py"
spec = importlib.util.spec_from_file_location("bounded_etf", PATH)
etf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(etf)


class EtfTests(unittest.TestCase):
    def test_empty_list_is_canonical_nil(self):
        self.assertEqual(etf.encode([]), b"\x83j")
        self.assertEqual(etf.encode([[]]), b"\x83l\x00\x00\x00\x01jj")

    def test_depth_nodes_and_total_bytes_fail_before_output(self):
        deep = None
        for _ in range(65):
            deep = [deep]
        with self.assertRaises(ValueError):
            etf.encode(deep)
        with mock.patch.object(etf, "MAX_NODES", 3):
            with self.assertRaises(ValueError):
                etf.encode([None, None, None])
        with mock.patch.object(etf, "MAX_BYTES", 16):
            with self.assertRaises(ValueError):
                etf.encode(["abcdefgh", "abcdefgh"])

    def test_invalid_text_nonfinite_and_excessive_integer(self):
        for value in ["\ud800", float("inf"), 1 << 4096]:
            with self.assertRaises(ValueError):
                etf.encode(value)
        self.assertTrue(etf.encode({"λ": [None, True, -257, "東京"]}).startswith(b"\x83t"))


if __name__ == "__main__":
    unittest.main()
