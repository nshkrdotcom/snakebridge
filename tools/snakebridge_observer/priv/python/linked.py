"""Observe explicitly selected unary callables inside the bounded build worker."""
import hashlib
import importlib
import inspect
import json
import os
import re
import sys

_SYMBOL = re.compile(r"[a-z][a-z0-9_]*\Z", re.ASCII)
_CALLABLE = re.compile(r"(?:[A-Z][A-Za-z0-9_]*\.)?[a-z][a-z0-9_]*\Z", re.ASCII)
_TYPES = {"i64", "float", "boolean", "bytes", "string", "list", "handle"}


def digest(path):
    value = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(65_536), b""):
            value.update(block)
    return value.hexdigest()


def observe(row, accepted):
    name, library, symbol, arg, result = row
    module = importlib.import_module(library)
    path = symbol.split(".")
    owner = module
    if len(path) == 2:
        owner = getattr(module, path[0])
        if not isinstance(owner, type) or not isinstance(
            inspect.getattr_static(owner, path[1]), (classmethod, staticmethod)
        ):
            raise TypeError("expected class or static method")
    func = getattr(owner, path[-1])
    if not callable(func):
        raise TypeError("not callable")
    try:
        signature = inspect.signature(func)
    except (TypeError, ValueError):
        status = "unavailable"
    else:
        # Binding failure is evidence of an unsupported call, never missing
        # introspection. The explicit review option cannot override it.
        signature.bind(object())
        status = "observed"
    source = getattr(module, "__file__", None) or (
        sys._base_executable if sys.platform == "win32" else sys.executable
    )
    return {"source_sha256": digest(source),
            "callable": {"module": library, "path": path},
            "declared": {"input": arg, "output": result},
            "signature": status, "accepted": status == "observed" or name in accepted}


def selection(rows, accepted):
    if type(rows) is not list or not 1 <= len(rows) <= 4096:
        raise ValueError("invalid_selection")
    names = []
    for row in rows:
        if type(row) is not list or len(row) != 5 or not all(type(x) is str for x in row):
            raise ValueError("invalid_selection")
        name, library, symbol, arg, result = row
        if (not name or len(name.encode("utf-8")) > 256 or name in names
                or not _SYMBOL.fullmatch(library) or len(symbol) > 256 or not _CALLABLE.fullmatch(symbol)
                or arg not in _TYPES or result not in _TYPES or arg == result == "handle"):
            raise ValueError("invalid_or_duplicate_selection")
        names.append(name)
    if (type(accepted) is not list or any(type(x) is not str or x not in names for x in accepted)
            or len(set(accepted)) != len(accepted)):
        raise ValueError("invalid_review_acceptance")
    return {row[0]: observe(row, accepted) for row in rows}


def main():
    # Preserve the actual protocol FD before importing any selected module.
    # Even os.write(1, ...) becomes bounded diagnostics on stderr.
    with os.fdopen(os.dup(sys.stdout.fileno()), "w", encoding="utf-8") as protocol:
        os.dup2(sys.stderr.fileno(), sys.stdout.fileno())
        result = selection(json.loads(sys.argv[1]), json.loads(sys.argv[2]))
        json.dump(result, protocol, ensure_ascii=False, allow_nan=False,
                  sort_keys=True, separators=(",", ":"))


if __name__ == "__main__":
    main()
