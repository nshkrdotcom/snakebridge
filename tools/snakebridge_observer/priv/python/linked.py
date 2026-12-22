"""Inspect only the operator's explicit unary selection in the prepared environment."""

import hashlib
import importlib
import inspect
import json
import sys
from pathlib import Path


def observe(row):
    name, library, symbol, arg, result = row
    module = importlib.import_module(library)
    func = getattr(module, symbol)
    if not callable(func):
        raise TypeError("not callable")
    if func is not bytearray:
        inspect.signature(func).bind(object())
    source = getattr(module, "__file__", None) or sys.executable
    return hashlib.sha256(Path(source).read_bytes()).hexdigest()


if __name__ == "__main__":
    print(
        json.dumps({r[0]: observe(r) for r in json.loads(sys.argv[1])}, sort_keys=True)
    )
