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


def bind_pixels(module, open_stream, members, kind):
    from .pixels import checked, Sink
    receiver = getattr(module, members["receiver"])
    if not isinstance(receiver, type):
        raise ValueError("invalid receiver")

    def invoke(data, *rect):
        if kind == "bmp":
            fmt = "BMP"
        else:
            fmt, w, h, mode = checked(data, rect or None)
        with io.BytesIO(data) as stream:
            source = open_stream(stream, **{members["formats"]: [fmt]})
            try:
                if not isinstance(source, receiver):
                    raise ValueError("unexpected decoded receiver")
                size = getattr(source, members["size"])
                if kind == "bmp":
                    return list(size)
                if size != (w, h) or getattr(source, members["mode"]) != mode:
                    raise ValueError("inconsistent raster")
                getattr(source, members["decode"])()
                if not rect:
                    return {"width": w, "height": h, "mode": mode}
                x, y, width, height = rect
                crop = getattr(source, members["crop"])((x, y, x + width, y + height))
                try:
                    if not isinstance(crop, receiver):
                        raise ValueError("unexpected cropped receiver")
                    dict.clear(getattr(crop, members["metadata"]))
                    with Sink() as out:
                        getattr(crop, members["encode"])(out, **{members["encoding"]: "PNG"})
                        return out.getvalue()
                finally:
                    getattr(crop, members["close"])()
            finally:
                getattr(source, members["close"])()
    return invoke


def export_row(row):
    fields = {"keywords", "parameters", "name", "source_sha256", "library", "symbol", "output", "language", "binding_id", "ref"}
    if type(row) is not dict or set(row) - {"sources","members"} != fields:
        raise ValueError("invalid export")
    rules, keys = row["parameters"], row["keywords"]
    if (row["language"] != "python" or not text(row["name"], 256)
            or type(row["library"]) is not str or len(row["library"]) > 256 or not _MODULE.fullmatch(row["library"])
            or type(row["symbol"]) is not str or len(row["symbol"]) > 256 or not _SYMBOL.fullmatch(row["symbol"])
            or type(rules) is not list or len(rules) > 64 or type(keys) is not list or len(keys) > 64):
        raise ValueError("invalid export")
    names, types = [], []
    for rule in rules:
        if type(rule) is not dict or set(rule) not in ({"name","type","required"},
                {"name","type","required","min","max","nullable"}):
            raise ValueError("invalid parameter")
        name, kind = rule["name"], rule["type"]
        if (type(name) is not str or not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]{0,63}", name)
                or name in names or type(rule["required"]) is not bool
                or not rule["required"] and (name not in keys or "min" not in rule)):
            raise ValueError("invalid slot")
        if "min" in rule and (kind != "i64" or type(rule["nullable"]) is not bool
                or type(rule["min"]) is not int or type(rule["max"]) is not int
                or not -(2**63) <= rule["min"] <= rule["max"] < 2**63):
            raise ValueError("invalid bounds")
        names.append(name)
        types.append(kind)
        if name in keys:
            rule["name"] = sys.intern(name)
    out = row["output"]
    if [name for name in names if name in keys] != keys:
        raise ValueError("invalid keyword placement")
    if types[:1] in (["raster"], ["bmp"]):
        members = row.get("members")
        roles = {"close", "crop", "decode", "encode", "encoding", "formats", "metadata", "mode", "receiver", "size"}
        if (type(members) is not dict or set(members) != roles or
                any(type(v) is not str or len(v) > 64 or not _SYMBOL.fullmatch(v) for v in members.values())):
            raise ValueError("invalid image binding")
    elif "members" in row:
        raise ValueError("unexpected members")
    if types[:1] == ["raster"]:
        valid = not keys and ((len(types) == 1 and out == "json") or
                (types[1:] == ["i64"] * 4 and out == "bytes"
                 and all(r.get("nullable") is False for r in rules[1:])))
    elif len(types) == 1 and types[0] in ("json_bytes","reader","bmp"):
        valid = not keys and out == {"json_bytes":"json","reader":"bytes","bmp":"list"}[types[0]]
    else:
        valid = (out in _TYPES and all(t in _TYPES for t in types)
                 and ("handle" not in types or (len(types) == 1 and out != "handle")))
    if not valid:
        raise ValueError("invalid export ownership policy")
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
            budget[1] -= 1 if kind == "boolean" else 8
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
            if "members" in row:
                func = bind_pixels(module, func, row["members"], row["parameters"][0]["type"])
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
        args, options = [], {}
        for rule in row["parameters"]:
            name, kind = rule["name"], rule["type"]
            if name not in values:
                if rule["required"]:
                    raise ValueError("missing required argument")
                continue
            item = values.pop(name)
            if kind == "handle":
                if (scope is None or scope != self.scope or set(item) != {"type", "value"}
                        or item["type"] != "handle"):
                    raise ValueError("invalid scoped handle")
                value = self.buffer(item["value"])
            elif rule.get("nullable") and item == {"type": "null"}:
                value = None
            else:
                domain = "bytes" if kind in ("reader", "bmp", "json_bytes","raster") else kind
                value = load(item, domain)
                if "min" in rule and not rule["min"] <= value <= rule["max"]:
                    raise ValueError("argument range")
            if name in row["keywords"]:
                options[name] = value
            else:
                args.append(value)
        if values:
            raise ValueError("unknown argument")
        if row["output"] == "handle" and (
            scope is None or self.scope != scope or len(self.objects) >= 32
        ):
            raise ValueError("invalid scope")
        return (row, func), (args, options), scope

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
        args, options = arg
        rules = row["parameters"]
        kind = rules[0]["type"] if rules else None
        try:
            if kind == "reader":
                with func(io.BytesIO(args[0])) as reader:
                    result = reader.read(262_145)
                    if len(result) > 262_144:
                        raise ConversionLimit("reader output limit")
            else:
                if kind == "json_bytes":
                    check_integer_tokens(args[0])
                result = func(*args, **options)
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
