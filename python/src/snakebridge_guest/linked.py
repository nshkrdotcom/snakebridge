"""Reviewed named arguments for the linked serial profile."""

import io
import hashlib
import importlib
import json
import math
import re
import sys
import secrets
from snakepit_guest.driver import serve

MAX_BYTES = 1_048_576
MAX_NODES = 10_000
_HANDLE_LIMIT = 32
_DIGEST = re.compile(r"[0-9a-f]{64}\Z", re.ASCII)
_MODULE = re.compile(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\Z", re.ASCII)
_SYMBOL = re.compile(r"[A-Za-z][A-Za-z0-9_]*\Z", re.ASCII)
_TYPES = {"i64", "float", "boolean", "bytes", "string", "list", "handle", "json"}


class ConversionLimit(ValueError):
    """A completed copy cannot be represented in the declared portable domain."""


def text(value, limit=MAX_BYTES):
    if type(value) is not str:
        raise ValueError("invalid text")
    if len(value) > limit:
        raise ConversionLimit("text limit")
    encoded = value.encode("utf-8")
    if len(encoded) > limit:
        raise ConversionLimit("text limit")
    return value


def failure(code, error, *, foreign=False):
    # Formatting is user code too. Never let a broken hook replace the original
    # execution evidence; truncation happens before the UTF-8 allocation.
    try:
        message = str(error)
    except Exception:
        message = "Foreign call failed" if foreign else "Invalid foreign result"
    message = message[:4096].encode("utf-8", "replace")[:4096].decode("utf-8", "ignore")
    if not message:
        message = "Foreign call failed" if foreign else "Invalid foreign result"
    details = []
    if foreign:
        name = type(error).__name__[:256].encode("utf-8", "replace")[:256].decode("utf-8", "ignore")
        details = [["type", dict(type="string", value=name)]]
    return dict(type="null"), dict(code=code, message=message,
                                   details=dict(type="map", value=details)), None


def file_digest(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(65_536), b""):
            digest.update(block)
    return digest.hexdigest()


def export_row(row):
    fields = {"slot", "parameters", "name", "source_sha256", "library", "symbol", "input", "output", "language", "binding_id", "ref"}
    if type(row) is not dict or set(row) - {"sources"} != fields:
        raise ValueError("invalid export")
    if (row["language"] != "python" or not text(row["name"], 256)
            or type(row["library"]) is not str or len(row["library"]) > 256 or not _MODULE.fullmatch(row["library"])
            or type(row["symbol"]) is not str or len(row["symbol"]) > 256 or not _SYMBOL.fullmatch(row["symbol"])
            or type(row["input"]) is not str or type(row["output"]) is not str
            or not ((row["input"] in _TYPES and row["output"] in _TYPES)
                    or (row["input"], row["output"]) in {
                        ("json_bytes", "json"), ("reader", "bytes"), ("bmp", "list"), ("raster","json"), ("raster","bytes")})
            or row["input"] == row["output"] == "handle"):
        raise ValueError("invalid export ownership policy")
    rules = row["parameters"]
    names = {row["slot"]}
    if (type(rules) is not list or len(rules) >= 64 or
            (rules and row["input"] not in ((_TYPES - {"handle"}) | {"raster"}))):
        raise ValueError("invalid options")
    for rule in rules:
        if (type(rule) is not dict or set(rule) != {"name", "min", "max", "nullable", "required"}
                or type(rule["name"]) is not str or not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]{0,63}", rule["name"])
                or type(rule["required"]) is not bool or rule["name"] in names or type(rule["nullable"]) is not bool
                or type(rule["min"]) is not int or type(rule["max"]) is not int
                or rule["min"] > rule["max"]):
            raise ValueError("invalid option")
        # Native vectorcall implementations can require interned keyword names.
        # Intern only bounded names from the installed table, never caller keys.
        rule["name"] = sys.intern(rule["name"])
        names.add(rule["name"])
    if not all(type(k) is str and re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]{0,63}", k) for k in names):
        raise ValueError("invalid slot")
    sources = row.get("sources", {})
    if type(sources) is not dict or not all(
            re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.]*", k, re.ASCII) and type(v) is str and _DIGEST.fullmatch(v)
            for k, v in sources.items()):
        raise ValueError("invalid source evidence")
    ref = row["ref"]
    if (any(type(row[k]) is not str or not _DIGEST.fullmatch(row[k]) for k in ("source_sha256", "binding_id"))
            or type(ref) is not dict or set(ref) != {"operation_id", "interface_id"}
            or any(type(v) is not str or not _DIGEST.fullmatch(v) for v in ref.values())):
        raise ValueError("invalid export identity")
    return row


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate export field")
        result[key] = value
    return result


def check(kind, value):
    if kind == "list":
        if type(value) is not list:
            raise ValueError("expected list")
        if len(value) >= MAX_NODES:
            raise ConversionLimit("list limit")
        for item in value:
            check("i64", item)
        if sum(len(str(item)) for item in value) > MAX_BYTES:
            raise ValueError("value limit")
    elif kind == "i64":
        if type(value) is not int or not -(2**63) <= value < 2**63:
            raise ValueError("integer range")
    elif kind == "float":
        if type(value) is not float or not math.isfinite(value):
            raise ValueError("finite float required")
    elif type(value) is not {"boolean": bool, "bytes": bytes, "string": str}.get(kind):
        raise ValueError("wrong value type")
    elif kind == "string":
        text(value)
    elif kind == "bytes" and len(value) > MAX_BYTES:
        raise ConversionLimit("bytes limit")
    return value


def check_integer_tokens(data):
    """Guard integer lexemes before the parser rounds or drops duplicate keys."""
    i = 0
    while i < len(data):
        byte = data[i]
        i += 1
        if byte == 34:
            while i < len(data):
                char = data[i]
                i += 1
                if char == 34:
                    break
                if char == 92:
                    i += 1
        elif byte == 45 or 48 <= byte <= 57:
            negative = byte == 45
            start = i if negative else i - 1
            floating = False
            while i < len(data) and data[i] in b"0123456789.eE+-":
                floating |= data[i] in b".eE"
                i += 1
            if not floating:
                bound = b"9223372036854775808" if negative else b"9223372036854775807"
                if i - start > 19 or (i - start == 19 and data[start:i] > bound):
                    raise ConversionLimit("integer range")


def json_value(value, *, encode, depth=0, budget=None):
    if budget is None:
        budget = [MAX_NODES, MAX_BYTES]
    budget[0] -= 1
    if depth > 32 or budget[0] < 0:
        raise ConversionLimit("JSON structure limit")

    def child(item):
        return json_value(item, encode=encode, depth=depth + 1, budget=budget)

    def string(item):
        text(item, budget[1])
        budget[1] -= len(item.encode())
        return item

    def key(item):
        budget[0] -= 1
        if budget[0] < 0:
            raise ConversionLimit("JSON structure limit")
        return string(item)

    if encode:
        if value is None:
            return dict(type="null")
        if type(value) is dict:
            return dict(type="map", value=[[key(k), child(v)] for k, v in sorted(value.items())])
        if type(value) is list:
            return dict(type="list", value=[child(v) for v in value])
        if type(value) is str:
            string(value)
        kind = {str: "string", bool: "boolean", float: "float", int: "i64"}.get(type(value))
        if kind is None:
            raise ValueError("JSON scalar")
        if kind == "i64" and not -(2**63) <= value < 2**63:
            raise ConversionLimit("integer range")
        if kind != "string":
            budget[1] -= 8 if kind == "float" else 1 if kind == "boolean" else len(str(value))
            if budget[1] < 0:
                raise ConversionLimit("JSON byte limit")
        return dump(value, kind)
    if value == {"type": "null"}:
        return None
    if type(value) is not dict or set(value) != {"type", "value"}:
        raise ValueError("JSON value")
    tag, data = value["type"], value["value"]
    if tag == "map" and type(data) is list:
        return unique_pairs((key(k), child(v)) for k, v in data)
    if tag == "list" and type(data) is list:
        return [child(v) for v in data]
    if tag not in ("string", "integer", "boolean", "float"):
        raise ValueError("JSON scalar")
    return string(load(value)) if tag == "string" else load(value)


def load(v, kind=None):
    if kind == "json":
        return json_value(v, encode=False)
    if type(v) is not dict or set(v) != {"type", "value"} or type(v["type"]) is not str:
        raise ValueError("invalid value")
    tag = v["type"]
    if tag not in {"integer", "list", "float", "boolean", "bytes", "string"}:
        raise ValueError("unexpected tag")
    actual = "i64" if tag == "integer" else tag
    if kind is not None and actual != kind:
        raise ValueError("unexpected argument")
    value = v["value"]
    if tag == "integer":
        if type(value) is not str or len(value) > 20 or str(int(value)) != value:
            raise ValueError("invalid integer")
        value = int(value)
    elif tag == "list":
        if type(value) is not list:
            raise ValueError("list")
        value = [load(x, "i64") for x in value]
    return check(actual, value)


def dump(v, kind):
    if kind == "json":
        return json_value(v, encode=True)
    check(kind, v)
    if kind == "list":
        return dict(type="list", value=[dump(x, "i64") for x in v])
    if kind == "i64":
        return dict(type="integer", value=str(v))
    return dict(type=kind, value=v)


def open_scope(payload):
    match payload:
        case {"type": "map", "value": list() as pairs} if len(payload) == 2 and len(pairs) == 8:
            pass
        case _:
            raise ValueError("invalid scope")
    fields = {}
    for pair in pairs:
        match pair:
            case [str() as key, value] if key not in fields:
                pass
            case _:
                raise ValueError("invalid scope entry")
        if key == "pool" and value == {"type": "null"}:
            fields[key] = None
        elif key == "generation" and 0 <= (n := load(value, "i64")) <= 0xFFFFFFFF:
            fields[key] = n
        elif key in {"authority_id", "authority_epoch", "domain_id", "domain_epoch", "owner_id", "id"}:
            text = load(value, "string")
            if not 1 <= len(text.encode()) <= 256:
                raise ValueError("invalid scope identity")
            fields[key] = text
        else:
            raise ValueError("invalid scope field")
    return fields


class Handler:
    def __init__(self, path, deployment):
        self.deployment = deployment
        with open(path, "rb") as stream:
            data = stream.read(MAX_BYTES + 1)
        if not 1 <= len(data) <= MAX_BYTES:
            raise ValueError("exports limit")
        self.digest = hashlib.sha256(data).hexdigest()
        self.exports = {}
        self.scope = None
        self.objects = {}
        rows = json.loads(data, object_pairs_hook=unique_pairs)
        if type(rows) is not list or not 1 <= len(rows) <= 4096:
            raise ValueError("expected nonempty exports")
        # The entire table is validated before any selected module is imported.
        rows = [export_row(row) for row in rows]
        if any(a["name"] >= b["name"] for a, b in zip(rows, rows[1:])):
            raise ValueError("exports must be strictly ordered")
        verified = {}
        for row in rows:
            module = importlib.import_module(row["library"])
            for name, expected in {**row.get("sources", {}), row["library"]: row["source_sha256"]}.items():
                if name not in verified:
                    origin = sys.modules[name].__spec__.origin
                    if origin in ("built-in", "frozen"):
                        origin = sys._base_executable if sys.platform == "win32" else sys.executable
                    verified[name] = file_digest(origin)
                if verified[name] != expected:
                    raise ValueError(f"changed library: {name}")
            func = getattr(module, row["symbol"])
            if not callable(func):
                raise ValueError("export is not callable")
            self.exports[row["name"]] = (row, func)

    def describe(self):
        return self.digest, self.deployment

    def buffer(self, handle):
        if type(handle) is not dict or type(handle.get("id")) is not str:
            raise ValueError("invalid handle")
        entry = self.objects.get(handle["id"])
        if entry is None or handle != entry[0]:
            raise ValueError("invalid handle")
        return entry[1]

    def prepare(self, op, scope):
        if op["namespace"] == "snakepit.resource":
            return None, op, scope
        row, func = self.exports[op["name"]]
        if op["namespace"] != "python" or op["ref"] != row["ref"]:
            raise ValueError("unapproved export")
        roots = op["payload"]
        if roots["type"] != "slots":
            raise ValueError("expected named arguments")
        values = unique_pairs(roots["value"])
        payload = values.pop(row["slot"])
        if not row["parameters"] and values:
            raise ValueError("unexpected arguments")
        if row["input"] == "handle":
            if scope is None or scope != self.scope:
                raise ValueError("invalid scope")
            if set(payload) != {"type", "value"} or payload["type"] != "handle":
                raise ValueError("handle required")
            arg = self.buffer(payload["value"])
        else:
            kind = row["input"]
            domain = "bytes" if kind in ("reader", "bmp", "json_bytes","raster") else kind
            if row["parameters"]:
                primary = load(payload, domain)
                options = {}
                for rule in row["parameters"]:
                    name = rule["name"]
                    if rule["required"] and name not in values:
                        raise ValueError("missing required argument")
                    if name in values:
                        item = values.pop(name)
                        if rule["nullable"] and item == {"type": "null"}:
                            options[name] = None
                        else:
                            value = load(item, "i64")
                            if not rule["min"] <= value <= rule["max"]:
                                raise ValueError("option range")
                            options[name] = value
                if values:
                    raise ValueError("unknown option")
                arg = primary, options
            else:
                arg = load(payload, domain)
        if row["output"] == "handle" and (
            scope is None or self.scope != scope or len(self.objects) >= 32
        ):
            raise ValueError("invalid scope")
        return (row, func), arg, scope

    def invoke(self, prepared, budget_ms):
        binding, arg, scope = prepared
        if binding is None:
            if arg["name"] == "open_scope" and self.scope is None:
                return arg["payload"], None, ("open", open_scope(arg["payload"]))
            if self.scope is None or scope != self.scope:
                raise ValueError("invalid scope")
            if arg["name"] == "release":
                payload = arg["payload"]
                if (type(payload) is not dict or set(payload) != {"type", "value"}
                        or payload["type"] != "list" or type(payload["value"]) is not list
                        or len(payload["value"]) > _HANDLE_LIMIT):
                    raise ValueError("invalid release list")
                keys = []
                for item in payload["value"]:
                    if type(item) is not dict or set(item) != {"type", "value"} or item["type"] != "handle":
                        raise ValueError("invalid release handle")
                    handle = item["value"]
                    self.buffer(handle)
                    key = handle["id"]
                    if key in keys:
                        raise ValueError("duplicate release handle")
                    keys.append(key)
                return dict(type="null"), None, ("release", keys)
            if arg["name"] == "close_scope":
                return dict(type="null"), None, ("close", None)
            raise ValueError("unknown control")
        row, func = binding
        try:
            if row["input"] == "reader":
                with func(io.BytesIO(arg)) as reader:
                    result = reader.read(262_145)
                    if len(result) > 262_144:
                        raise ConversionLimit("reader output limit")
            elif row["input"] == "raster":
                from .raster import process
                data, rect = arg if row["parameters"] else (arg, None)
                result = process(func, data, rect)
            elif row.get("parameters"):
                primary, options = arg
                result = func(primary, **options)
            elif row["input"] == "bmp":
                with func(io.BytesIO(arg), formats=["BMP"]) as image:
                    result = list(image.size)
            else:
                if row["input"] == "json_bytes":
                    check_integer_tokens(arg)
                result = func(arg)
        except Exception as error:
            return failure("foreign_error", error, foreign=True)
        try:
            if row["output"] == "handle":
                if type(result) not in (bytes, bytearray) or len(result) > MAX_BYTES:
                    raise ValueError("expected a bounded buffer result")
            else:
                converted = dump(result, row["output"])
        except ConversionLimit as error:
            return failure("foreign_error", error, foreign=True)
        except (ValueError, TypeError, OverflowError) as error:
            return failure("invalid_foreign_result", error)
        if row["output"] == "handle":
            h = {
                k: scope[k]
                for k in (
                    "owner_id",
                    "authority_id",
                    "authority_epoch",
                    "domain_id",
                    "domain_epoch",
                )
            }
            h.update(
                id=secrets.token_hex(16),
                kind="buffer",
                scope_id=scope["id"],
                scope_generation=scope["generation"],
            )
            if h["id"] in self.objects:
                raise ValueError("duplicate")
            return dict(type="handle", value=h), None, ("put", (h, result))
        return converted, None, None

    def commit(self, staged):
        if staged[2] is None:
            return
        action, arg = staged[2]
        if action == "open":
            self.scope = arg
        elif action == "put":
            self.objects[arg[0]["id"]] = arg
        elif action == "release":
            for key in arg:
                self.objects.pop(key)
        elif action == "close":
            self.close_all()

    def abort(self, staged):
        # Only commit publishes references. The caller owns the staged tuple.
        del staged

    def close_all(self):
        self.objects.clear()
        self.scope = None


if __name__ == "__main__":
    serve(lambda: Handler(sys.argv[1], sys.argv[2]))
