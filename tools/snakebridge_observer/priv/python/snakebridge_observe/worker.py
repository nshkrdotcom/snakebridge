"""One isolated runtime-observation pass over an explicit list of public paths."""
import argparse
from pathlib import Path
import contextlib
import hashlib
import importlib
import importlib.machinery
import inspect
import json
import math
import os
import re
import stat
import sys
import sysconfig
import types

_MISSING = object()
_PARAMETERS = {
    inspect.Parameter.POSITIONAL_ONLY: "positional_only",
    inspect.Parameter.POSITIONAL_OR_KEYWORD: "positional_or_keyword",
    inspect.Parameter.VAR_POSITIONAL: "var_positional",
    inspect.Parameter.KEYWORD_ONLY: "keyword_only",
    inspect.Parameter.VAR_KEYWORD: "var_keyword",
}
_DIGEST = re.compile(r"[0-9a-f]{64}\Z", re.ASCII)


def _content_digest(path, budget, limit=16_777_216):
    """Hash a bounded regular file inside this already time-bounded child.

    Origin paths select bytes locally; only their digest leaves this process.
    Missing, large, symlinked, changed and unreadable origins stay unknown.
    """
    if type(path) is not str or budget[0] <= 0:
        return "unknown"
    descriptor = None
    try:
        if os.name == "nt":
            entry = os.lstat(path)
            if not stat.S_ISREG(entry.st_mode):
                return "unknown"
            descriptor = os.open(path, os.O_RDONLY | os.O_BINARY)
            if not os.path.samestat(entry, os.fstat(descriptor)):
                return "unknown"
        else:
            descriptor = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_size > min(limit, budget[0]):
            return "unknown"
        digest = hashlib.sha256()
        remaining = before.st_size
        while remaining:
            block = os.read(descriptor, min(65_536, remaining))
            if not block:
                return "unknown"
            digest.update(block)
            remaining -= len(block)
            budget[0] -= len(block)
        after = os.fstat(descriptor)
        identity = lambda item: (item.st_dev, item.st_ino, item.st_size, item.st_mtime_ns)
        return digest.hexdigest() if identity(before) == identity(after) else "unknown"
    except (OSError, ValueError):
        return "unknown"
    finally:
        if descriptor is not None:
            os.close(descriptor)


def observer_digest(budget):
    digest = hashlib.sha256()
    for name in ("__init__.py", "__main__.py", "worker.py", "static_inventory.py", "etf.py"):
        value = _content_digest(str(Path(__file__).with_name(name)), budget)
        if value == "unknown":
            return value
        digest.update(value.encode("ascii"))
    return digest.hexdigest()


def environment_evidence(module, observations, manifest_sha256=None):
    if manifest_sha256 is not None and not _DIGEST.fullmatch(manifest_sha256):
        raise ValueError("invalid_manifest_digest")
    names = {module.__name__}
    names.update(item["origin"][0] for item in observations if item.get("origin"))
    # Some bindings report their public package as __module__ even when
    # the implementation lives in a private native extension (e.g. orjson).
    package = module.__name__.split(".")[0] + "."
    native = {name for name, item in tuple(sys.modules.items())
              if name.startswith(package) and type(item) is types.ModuleType
              and isinstance(vars(item).get("__loader__"), importlib.machinery.ExtensionFileLoader)}
    names.update(native)
    budget = [67_108_864]
    modules = []
    interpreter = None
    for name in sorted(names):
        observed = sys.modules.get(name)
        spec = vars(observed).get("__spec__") if type(observed) is types.ModuleType else None
        origin = getattr(spec, "origin", None)
        if type(origin) is str and origin in ("built-in", "frozen"):
            if interpreter is None:
                program = sys._base_executable if os.name == "nt" else sys.executable
                interpreter = _content_digest(os.path.realpath(program), budget, budget[0])
            kind, digest = origin, interpreter
        elif type(origin) is str:
            kind, digest = "native" if name in native else "file", _content_digest(origin, budget)
        else:
            kind, digest = "unknown", "unknown"
        modules.append({"identity": [name], "origin": kind, "content_sha256": digest})
    return {
        "schema": "snakebridge.environment/1",
        "observer": {"name": "snakebridge_observe", "version": "1.0.0",
                     "content_sha256": observer_digest(budget)},
        "python": {"implementation": sys.implementation.name, "version": sys.version.split()[0],
                   "cache_tag": sys.implementation.cache_tag or "unknown",
                   "platform": sysconfig.get_platform(), "soabi": sysconfig.get_config_var("SOABI") or "unknown"},
        "modules": modules, "manifest_sha256": manifest_sha256 or "unknown", "stubs": "not_observed",
    }


def _literal(value, depth=0):
    if depth > 8:
        return False
    if value is None or type(value) is bool:
        return True
    if type(value) is int:
        return value.bit_length() <= 4096
    if type(value) is float:
        return math.isfinite(value)
    if type(value) is str:
        return len(value.encode("utf-8")) <= 4096
    if type(value) is list:
        return len(value) <= 128 and all(_literal(item, depth + 1) for item in value)
    if type(value) is dict:
        return len(value) <= 128 and all(type(key) is str and _literal(key, depth + 1) and _literal(item, depth + 1)
                                         for key, item in value.items())
    return False


def _default(value):
    if value is inspect.Parameter.empty:
        return {"status": "missing"}
    if _literal(value):
        return {"status": "literal", "value": value}
    return {"status": "present_unknown"}


def _annotation(value):
    for item, name in [(bool, "boolean"), (int, "integer"), (float, "float"), (str, "text"), (bytes, "bytes"), (type(None), "null")]:
        if value is item:
            return name
    # Forward references are retained as observations, never evaluated.
    if type(value) is str and 0 < len(value) <= 1024:
        return {"kind": "python", "identity": [value]}
    return "unknown"


def linked_annotation(value):
    """Retain ambiguous annotations without evaluating forward references."""
    import ast
    import typing
    from .static_inventory import annotation

    if value is inspect.Signature.empty:
        return "unknown"
    if type(value) is str and len(value) <= 1024:
        arms = annotation(ast.Constant(value), {})
        if len(arms) > 1:
            return {"alternatives": arms}
    origin = typing.get_origin(value)
    if origin is typing.Union or type(value) is types.UnionType:
        arms = []
        for member in typing.get_args(value):
            if member is type(None):
                arms.append("None")
            elif any(member is t for t in (int, bool, str, float, bytes)):
                arms.append(member.__name__)
            else:
                arms.append({"unsupported": "runtime_type"})
        return {"alternatives": arms}
    observed = _annotation(value)
    if observed == "unknown":
        return {"unsupported": "runtime_type"}
    return observed


def observe(module, qualified, annotation=_annotation):
    parts = qualified.split(".")
    if len(parts) > 31 or not all(part and len(part.encode("utf-8")) <= 1024 for part in parts):
        raise ValueError("invalid_symbol_path")
    owner = module
    for part in parts[:-1]:
        owner = inspect.getattr_static(owner, part, _MISSING)
        if owner is _MISSING:
            raise ValueError("missing_symbol")
    item = inspect.getattr_static(owner, parts[-1], _MISSING)
    if item is _MISSING:
        raise ValueError("missing_symbol")
    bound = False
    if isinstance(item, staticmethod):
        kind, subject = "static_method", item.__func__
    elif isinstance(item, classmethod):
        kind, subject, bound = "class_method", item.__func__, True
    elif isinstance(owner, type) and (inspect.isfunction(item) or inspect.ismethoddescriptor(item)):
        kind, subject, bound = "method", item, True
    elif isinstance(item, type):
        kind, subject = "construct", item
    elif isinstance(item, property):
        kind, subject = "attr", item
    elif callable(item):
        kind, subject = "call", item
    else:
        kind, subject = "get", item
    result = {
        "identity": [module.__name__, *parts], "kind": kind,
        "route": {"module": module.__name__, "path": parts},
        "provenance": {"source": "runtime", "python": sys.version.split()[0]},
        "signatures": "unknown", "activity": "unknown", "availability": "observed",
    }
    if kind == "get" and type(subject) is int and -(2**63) <= subject < 2**63:
        result["integer"] = subject
    if type(subject) in (types.FunctionType, types.BuiltinFunctionType):
        defining_module, qualified_name = subject.__module__, subject.__qualname__
    elif isinstance(subject, type):
        defining_module = inspect.getattr_static(subject, "__module__", None)
        qualified_name = inspect.getattr_static(subject, "__qualname__", None)
    else:
        defining_module, qualified_name = None, None
    if type(defining_module) is str and type(qualified_name) is str:
        origin = [defining_module, *qualified_name.split(".")]
        if len(origin) <= 32 and all(0 < len(part.encode("utf-8")) <= 1024 for part in origin):
            result["origin"] = origin
    # Static lookup returns the *descriptor* for a Python function's __doc__.
    # Exact built-in callable/property types have safe storage access; custom
    # instances retain static lookup so their descriptors are not executed.
    raw_doc = (subject.__doc__ if type(subject) in
               (types.FunctionType, types.BuiltinFunctionType, property)
               else inspect.getattr_static(subject, "__doc__", None))
    if type(raw_doc) is str:
        result["doc"] = raw_doc
    if kind in ("get", "attr"):
        return result
    try:
        signature = inspect.signature(subject, follow_wrapped=True, eval_str=False)
    except (TypeError, ValueError):
        return result
    parameters = list(signature.parameters.values())
    if bound and parameters and parameters[0].kind in (inspect.Parameter.POSITIONAL_ONLY, inspect.Parameter.POSITIONAL_OR_KEYWORD):
        parameters = parameters[1:]
    result["signatures"] = [{
        "provenance": {"source": "inspect.signature", "binding": "receiver_bound" if bound else "as_observed"},
        "parameters": [{"name": p.name, "kind": _PARAMETERS[p.kind], "type": annotation(p.annotation),
                        "default": _default(p.default)} for p in parameters],
        "returns": annotation(signature.return_annotation),
    }]
    result["activity"] = "async" if inspect.iscoroutinefunction(subject) else "sync"
    return result


def installed_stub(module, source, search):
    """Search one selected module, never import stub code or walk package trees."""
    from .static_inventory import inventory
    name, *rest = module.split(".")
    for directory in search:
        root = Path(directory, name + "-stubs")
        base = root.joinpath(*rest)
        candidates = [base / "__init__.pyi"]
        if rest:
            candidates.append(base.with_suffix(".pyi"))
        for path in candidates:
            if path.is_file():
                marker = root / "py.typed"
                partial = False
                if marker.is_file():
                    with marker.open("rb") as file:
                        partial = b"partial" in file.read(4096).splitlines()
                return dict(inventory(module, path, stub=True), origin="stub_package", partial=partial)
    if source:
        source = Path(source)
        path = source.with_name(source.name.split(".")[0] + ".pyi")
        if path.is_file():
            return dict(inventory(module, path, stub=True), origin="adjacent")
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--module", required=True)
    parser.add_argument("--receiver", action="append", default=[])
    parser.add_argument("--symbol", action="append", default=[])
    parser.add_argument("--surface", choices=("preferred", "full", "linked"), default="preferred")
    parser.add_argument("--manifest-sha256")
    options = parser.parse_args()
    if len(options.symbol) > 256:
        raise SystemExit("selection_limit")
    protocol = os.fdopen(os.dup(sys.stdout.fileno()), "w", encoding="utf-8")
    os.dup2(sys.stderr.fileno(), sys.stdout.fileno())
    with contextlib.redirect_stdout(sys.stderr):
        module = importlib.import_module(options.module)
        observations, failures = [], []
        names = options.symbol
        if not names:
            public = vars(module).get("__all__")
            if public is not None and (type(public) not in (list, tuple) or
                                       not all(type(x) is str and x.isidentifier() for x in public)):
                raise SystemExit("invalid_public_exports")
            roots = public if public is not None else [k for k in vars(module) if not k.startswith("_")]
            names = []
            for name in sorted(set(roots)):
                item = inspect.getattr_static(module, name, _MISSING)
                if options.surface == "full" or public is not None or callable(item):
                    names.append(name)
                if options.surface == "full" and type(item) is type:
                    names.extend(name + "." + part for part in sorted(vars(item))
                                 if not part.startswith("_"))
        for name in options.receiver:
            item = inspect.getattr_static(module, name, _MISSING)
            if type(item) is not type or name not in names:
                raise SystemExit("invalid_receiver")
            names.extend(name + "." + part for part in sorted(vars(item))
                         if not part.startswith("_"))
        if len(names) > 4096:
            raise SystemExit("selection_limit")
        annotation = linked_annotation if options.surface == "linked" else _annotation
        for symbol in names:
            try:
                observations.append(observe(module, symbol, annotation))
            except Exception as error:
                failures.append({"identity": [options.module, *symbol.split(".")],
                                 "reason": type(error).__name__,
                                 "availability": "missing" if str(error) == "missing_symbol" else "inspection_error"})
        environment = environment_evidence(module, observations, options.manifest_sha256)
    extra = {}
    if options.surface == "linked":
        program = sys._base_executable if os.name == "nt" else sys.executable
        extra["interpreter_sha256"] = _content_digest(os.path.realpath(program), [134217728], 134217728)
        stub = installed_stub(options.module, getattr(module, "__file__", None), sys.path)
        if stub:
            extra["stub"] = stub
            environment["stubs"] = "observed"
    json.dump({**extra, "schema": "snakebridge.observation/2", "root": options.module,
               "coverage": "explicit" if options.symbol else "module_" + options.surface, "symbols": observations, "failures": failures,
               "environment": environment},
              protocol, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
    protocol.close()


if __name__ == "__main__":
    main()
