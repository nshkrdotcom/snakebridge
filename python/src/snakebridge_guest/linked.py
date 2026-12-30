"""General reviewed named-slot runtime for Python guests (Phase 3)."""

import hashlib
import importlib
import io
import json
import math
import re
import secrets
import sys
from snakepit_guest.driver import serve
from .guest import finalize_resource

MAX_BYTES = 1_048_576
MAX_NODES = 10_000
_HANDLE_LIMIT = 32
_DIGEST = re.compile(r"[0-9a-f]{64}\Z", re.ASCII)
_MODULE = re.compile(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\Z", re.ASCII)
_SYMBOL = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*\Z", re.ASCII)
_IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,63}\Z", re.ASCII)
_PRIMITIVES = frozenset((
    "unit", "boolean", "i8", "i16", "i32", "i64",
    "u8", "u16", "u32", "u64", "f32", "f64", "string", "bytes", "json", "dynamic",
))
_INT_RANGES = {
    "i8": (-(2**7), 2**7 - 1),
    "i16": (-(2**15), 2**15 - 1),
    "i32": (-(2**31), 2**31 - 1),
    "i64": (-(2**63), 2**63 - 1),
    "u8": (0, 2**8 - 1),
    "u16": (0, 2**16 - 1),
    "u32": (0, 2**32 - 1),
    "u64": (0, 2**64 - 1),
}
_CALL_KINDS = frozenset((
    "call", "construct", "method", "class_method", "static_method", "attr", "set_attr",
))
_MODES = frozenset(("borrow", "borrow_mut", "consume"))
_RULE_KEYS = frozenset(("name", "type", "required", "nullable", "min", "max", "mode"))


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
    return dict(type="null"), dict(
        code=code, message=message, details=dict(type="map", value=details)
    ), None


def file_digest(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(65_536), b""):
            digest.update(block)
    return digest.hexdigest()


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate field")
        result[key] = value
    return result


def valid_type_spec(spec, depth=32):
    if depth < 0:
        return False
    if type(spec) is str:
        return spec in _PRIMITIVES
    if type(spec) is not dict or len(spec) != 1:
        return False
    key, val = next(iter(spec.items()))
    if key == "json_document":
        return val in ("bytes", "string")
    if key == "handle":
        return type(val) is str and _IDENT.fullmatch(val) is not None
    if key in ("list", "map", "option"):
        return valid_type_spec(val, depth - 1)
    if key == "tuple":
        return type(val) is list and 1 <= len(val) <= 32 and all(valid_type_spec(t, depth - 1) for t in val)
    if key == "record":
        if type(val) is not list or not 1 <= len(val) <= 64:
            return False
        seen = set()
        for f in val:
            if (type(f) is not dict or set(f) != {"name", "type", "required"}
                    or type(f["name"]) is not str or not _IDENT.fullmatch(f["name"])
                    or f["name"] in seen or type(f["required"]) is not bool
                    or not valid_type_spec(f["type"], depth - 1)):
                return False
            seen.add(f["name"])
        return True
    if key == "enum":
        if type(val) is not dict or set(val) != {"repr", "values"} or type(val["values"]) is not list:
            return False
        if not 1 <= len(val["values"]) <= 256:
            return False
        if val["repr"] == "i64":
            lo, hi = _INT_RANGES["i64"]
            return all(type(v) is int and lo <= v <= hi for v in val["values"]) and len(set(val["values"])) == len(val["values"])
        if val["repr"] == "string":
            return all(type(v) is str for v in val["values"]) and len(set(val["values"])) == len(val["values"])
        return False
    if key == "flags":
        return type(val) is int and 0 <= val < 2**64
    if key == "variant":
        return (type(val) is dict and 1 <= len(val) <= 64
                and all(type(k) is str and _IDENT.fullmatch(k) and valid_type_spec(v, depth - 1)
                        for k, v in val.items()))
    return False


def contains_handle(spec):
    if type(spec) is not dict:
        return False
    if "handle" in spec:
        return True
    if "list" in spec:
        return contains_handle(spec["list"])
    if "map" in spec:
        return contains_handle(spec["map"])
    if "option" in spec:
        return contains_handle(spec["option"])
    if "tuple" in spec:
        return any(contains_handle(t) for t in spec["tuple"])
    if "record" in spec:
        return any(contains_handle(f["type"]) for f in spec["record"])
    if "variant" in spec:
        return any(contains_handle(v) for v in spec["variant"].values())
    return False


def output_handle_kind(spec):
    if type(spec) is dict:
        if "handle" in spec:
            return spec["handle"], False
        if "option" in spec and type(spec["option"]) is dict and "handle" in spec["option"]:
            return spec["option"]["handle"], True
    return None, False


def export_row(row):
    required = {"keywords", "parameters", "name", "source_sha256", "library", "symbol",
                "output", "language", "binding_id", "ref"}
    optional = {"read_limit", "sources", "call_kind", "receiver_type", "finalizer"}
    if type(row) is not dict or set(row) - optional != required:
        raise ValueError("invalid export")
    if "read_limit" in row and (type(row["read_limit"]) is not int or
            not 1 <= row["read_limit"] <= MAX_BYTES or row["output"] != "bytes"):
        raise ValueError("invalid bounded reader")
    rules, keys = row["parameters"], row["keywords"]
    call_kind = row.get("call_kind", "call")
    if (row["language"] != "python" or not text(row["name"], 256)
            or call_kind not in _CALL_KINDS
            or type(row["library"]) is not str or len(row["library"]) > 256 or not _MODULE.fullmatch(row["library"])
            or type(row["symbol"]) is not str or len(row["symbol"]) > 256 or not _SYMBOL.fullmatch(row["symbol"])
            or type(rules) is not list or len(rules) > 64 or type(keys) is not list or len(keys) > 64):
        raise ValueError("invalid export")
    if "receiver_type" in row:
        rt = row["receiver_type"]
        if type(rt) is not str or len(rt) > 256 or not _SYMBOL.fullmatch(rt):
            raise ValueError("invalid receiver_type")
    if "finalizer" in row:
        fin = row["finalizer"]
        if type(fin) is not str or not _IDENT.fullmatch(fin):
            raise ValueError("invalid finalizer")
    names = []
    for rule in rules:
        if type(rule) is not dict or not set(rule).issubset(_RULE_KEYS) or not {"name", "type", "required"}.issubset(rule):
            raise ValueError("invalid parameter")
        name, kind = rule["name"], rule["type"]
        if (type(name) is not str or not _IDENT.fullmatch(name)
                or name in names or type(rule["required"]) is not bool
                or not valid_type_spec(kind)):
            raise ValueError("invalid slot")
        if not rule["required"] and name not in keys:
            raise ValueError("optional parameter must be a keyword")
        if "nullable" in rule and type(rule["nullable"]) is not bool:
            raise ValueError("invalid nullable")
        if "min" in rule or "max" in rule:
            if not ("min" in rule and "max" in rule) or kind not in _INT_RANGES:
                raise ValueError("invalid bounds")
            lo_lim, hi_lim = _INT_RANGES[kind]
            if (type(rule["min"]) is not int or type(rule["max"]) is not int
                    or not lo_lim <= rule["min"] <= rule["max"] <= hi_lim):
                raise ValueError("invalid bounds")
        if "mode" in rule:
            if rule["mode"] not in _MODES or not (type(kind) is dict and "handle" in kind):
                raise ValueError("invalid handle mode")
        names.append(name)
        if name in keys:
            rule["name"] = sys.intern(name)
    out = row["output"]
    if [name for name in names if name in keys] != keys:
        raise ValueError("invalid keyword placement")
    if not valid_type_spec(out):
        raise ValueError("invalid output type")
    if output_handle_kind(out)[0] is None and contains_handle(out):
        raise ValueError("nested handles in return value unsupported")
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
            return dict(type="string", value=value)
        if type(value) is bool:
            budget[1] -= 1
            if budget[1] < 0:
                raise ConversionLimit("JSON byte limit")
            return dict(type="boolean", value=value)
        if type(value) is float:
            if not math.isfinite(value):
                raise ValueError("finite float required")
            budget[1] -= 8
            if budget[1] < 0:
                raise ConversionLimit("JSON byte limit")
            return dict(type="float", value=value)
        if type(value) is int:
            if not -(2**63) <= value < 2**63:
                raise ConversionLimit("integer range")
            budget[1] -= 8
            if budget[1] < 0:
                raise ConversionLimit("JSON byte limit")
            return dict(type="integer", value=str(value))
        raise ValueError("JSON scalar")
    if value == {"type": "null"}:
        return None
    if type(value) is not dict or set(value) != {"type", "value"}:
        raise ValueError("JSON value")
    tag, data = value["type"], value["value"]
    if tag == "map" and type(data) is list:
        return unique_pairs((key(k), child(v)) for k, v in data)
    if tag == "list" and type(data) is list:
        return [child(v) for v in data]
    if tag == "string":
        return string(data)
    if tag == "boolean" and type(data) is bool:
        return data
    if tag == "float" and type(data) is float and math.isfinite(data):
        return data
    if tag == "integer" and type(data) is str and len(data) <= 20 and str(int(data)) == data:
        iv = int(data)
        if not -(2**63) <= iv < 2**63:
            raise ValueError("integer range")
        return iv
    raise ValueError("JSON scalar")


def dynamic_value(value, *, encode, depth=0, budget=None):
    if budget is None:
        budget = [MAX_NODES, MAX_BYTES]
    budget[0] -= 1
    if depth > 32 or budget[0] < 0:
        raise ConversionLimit("dynamic structure limit")

    def child(item):
        return dynamic_value(item, encode=encode, depth=depth + 1, budget=budget)

    def string(item):
        text(item, budget[1])
        budget[1] -= len(item.encode())
        return item

    def key(item):
        budget[0] -= 1
        if budget[0] < 0:
            raise ConversionLimit("dynamic structure limit")
        return string(item)

    if encode:
        if value is None:
            return dict(type="null")
        if isinstance(value, dict):
            return dict(type="map", value=[[key(k), child(v)] for k, v in sorted(value.items())])
        if isinstance(value, (list, tuple)):
            return dict(type="list", value=[child(v) for v in value])
        if type(value) is str:
            string(value)
            return dict(type="string", value=value)
        if type(value) in (bytes, bytearray):
            raw = bytes(value)
            if len(raw) > budget[1]:
                raise ConversionLimit("dynamic byte limit")
            budget[1] -= len(raw)
            return dict(type="bytes", value=raw)
        if type(value) is bool:
            budget[1] -= 1
            if budget[1] < 0:
                raise ConversionLimit("dynamic byte limit")
            return dict(type="boolean", value=value)
        if type(value) is float:
            if not math.isfinite(value):
                raise ValueError("finite float required")
            budget[1] -= 8
            if budget[1] < 0:
                raise ConversionLimit("dynamic byte limit")
            return dict(type="float", value=value)
        if type(value) is int:
            if not -(2**63) <= value < 2**63:
                raise ConversionLimit("integer range")
            budget[1] -= 8
            if budget[1] < 0:
                raise ConversionLimit("dynamic byte limit")
            return dict(type="integer", value=str(value))
        raise ValueError("dynamic value")
    if value == {"type": "null"}:
        return None
    if type(value) is not dict or set(value) != {"type", "value"}:
        raise ValueError("dynamic value")
    tag, data = value["type"], value["value"]
    if tag == "map" and type(data) is list:
        return unique_pairs((key(k), child(v)) for k, v in data)
    if tag == "list" and type(data) is list:
        return [child(v) for v in data]
    if tag == "string":
        return string(data)
    if tag == "bytes" and type(data) is bytes:
        if len(data) > budget[1]:
            raise ConversionLimit("dynamic byte limit")
        budget[1] -= len(data)
        return data
    if tag == "boolean" and type(data) is bool:
        return data
    if tag == "float" and type(data) is float and math.isfinite(data):
        return data
    if tag == "integer" and type(data) is str and len(data) <= 20 and str(int(data)) == data:
        iv = int(data)
        if not -(2**63) <= iv < 2**63:
            raise ValueError("integer range")
        return iv
    raise ValueError("dynamic value")


def load_value(v, spec, resolve_handle=None, depth=32):
    if depth < 0:
        raise ValueError("depth")
    if spec == "json":
        return json_value(v, encode=False)
    if spec == "dynamic":
        return dynamic_value(v, encode=False)
    if spec == "unit":
        if v != {"type": "null"}:
            raise ValueError("expected unit")
        return None
    if type(spec) is dict:
        if "option" in spec:
            if v == {"type": "null"}:
                return None
            return load_value(v, spec["option"], resolve_handle, depth - 1)
        if "handle" in spec:
            if (resolve_handle is None or type(v) is not dict
                    or set(v) != {"type", "value"} or v["type"] != "handle"):
                raise ValueError("invalid handle")
            return resolve_handle(v["value"], spec["handle"])
        if "list" in spec:
            if type(v) is not dict or v.get("type") != "list" or type(v.get("value")) is not list:
                raise ValueError("expected list")
            return [load_value(x, spec["list"], resolve_handle, depth - 1) for x in v["value"]]
        if "tuple" in spec:
            if type(v) is not dict or v.get("type") != "list" or type(v.get("value")) is not list:
                raise ValueError("expected tuple")
            elems = spec["tuple"]
            if len(v["value"]) != len(elems):
                raise ValueError("tuple arity")
            return tuple(load_value(x, t, resolve_handle, depth - 1) for x, t in zip(v["value"], elems))
        if "map" in spec:
            if type(v) is not dict or v.get("type") != "map" or type(v.get("value")) is not list:
                raise ValueError("expected map")
            return unique_pairs((k, load_value(val, spec["map"], resolve_handle, depth - 1)) for k, val in v["value"])
        if "record" in spec:
            if type(v) is not dict or v.get("type") != "map" or type(v.get("value")) is not list:
                raise ValueError("expected record")
            raw_map = unique_pairs(v["value"])
            out = {}
            for f in spec["record"]:
                fname = f["name"]
                if fname not in raw_map:
                    if f["required"]:
                        raise ValueError("missing record field")
                    continue
                out[fname] = load_value(raw_map.pop(fname), f["type"], resolve_handle, depth - 1)
            if raw_map:
                raise ValueError("unknown record field")
            return out
        if "enum" in spec:
            val = load_value(v, spec["enum"]["repr"], resolve_handle, depth - 1)
            if val not in spec["enum"]["values"]:
                raise ValueError("invalid enum value")
            return val
        if "flags" in spec:
            val = load_value(v, "u64", resolve_handle, depth - 1)
            if val & ~spec["flags"]:
                raise ValueError("invalid flags")
            return val
        if "variant" in spec:
            if type(v) is not dict or v.get("type") != "map" or type(v.get("value")) is not list:
                raise ValueError("expected variant")
            raw_map = unique_pairs(v["value"])
            if set(raw_map) != {"tag", "value"}:
                raise ValueError("invalid variant")
            tag = load_value(raw_map["tag"], "string", resolve_handle, depth - 1)
            if tag not in spec["variant"]:
                raise ValueError("unknown variant tag")
            return {"tag": tag, "value": load_value(raw_map["value"], spec["variant"][tag], resolve_handle, depth - 1)}
        raise ValueError("unsupported type")
    if type(v) is not dict or set(v) != {"type", "value"}:
        raise ValueError("invalid value")
    tag, data = v["type"], v["value"]
    if spec in _INT_RANGES:
        if tag != "integer" or type(data) is not str or len(data) > 20 or str(int(data)) != data:
            raise ValueError("invalid integer")
        iv = int(data)
        lo, hi = _INT_RANGES[spec]
        if not lo <= iv <= hi:
            raise ValueError("integer range")
        return iv
    if spec in ("f32", "f64"):
        if tag != "float" or type(data) is not float or not math.isfinite(data):
            raise ValueError("finite float required")
        return data
    if spec == "boolean":
        if tag != "boolean" or type(data) is not bool:
            raise ValueError("expected boolean")
        return data
    if spec == "string":
        if tag != "string":
            raise ValueError("expected string")
        return text(data)
    if spec == "bytes":
        if tag != "bytes" or type(data) is not bytes:
            raise ValueError("expected bytes")
        if len(data) > MAX_BYTES:
            raise ConversionLimit("bytes limit")
        return data
    raise ValueError("unexpected type")


def dump_value(v, spec, depth=32):
    if depth < 0:
        raise ConversionLimit("depth")
    if spec == "json":
        return json_value(v, encode=True)
    if spec == "dynamic":
        return dynamic_value(v, encode=True)
    if spec == "unit":
        if v is not None:
            raise ValueError("expected None for unit")
        return dict(type="null")
    if type(spec) is dict:
        if "option" in spec:
            if v is None:
                return dict(type="null")
            return dump_value(v, spec["option"], depth - 1)
        if "list" in spec:
            if type(v) is not list:
                raise ValueError("expected list")
            if len(v) >= MAX_NODES:
                raise ConversionLimit("list limit")
            return dict(type="list", value=[dump_value(x, spec["list"], depth - 1) for x in v])
        if "tuple" in spec:
            if not isinstance(v, (tuple, list)) or len(v) != len(spec["tuple"]):
                raise ValueError("expected tuple")
            return dict(type="list", value=[dump_value(x, t, depth - 1) for x, t in zip(v, spec["tuple"])])
        if "map" in spec:
            if type(v) is not dict:
                raise ValueError("expected dict")
            return dict(type="map", value=[[text(k), dump_value(val, spec["map"], depth - 1)] for k, val in sorted(v.items())])
        if "record" in spec:
            if type(v) is not dict:
                raise ValueError("expected record dict")
            pairs = []
            for f in sorted(spec["record"], key=lambda item: item["name"]):
                fname = f["name"]
                if fname not in v:
                    if f["required"]:
                        raise ValueError(f"missing record field: {fname}")
                    continue
                pairs.append([fname, dump_value(v[fname], f["type"], depth - 1)])
            return dict(type="map", value=pairs)
        if "enum" in spec:
            if v not in spec["enum"]["values"]:
                raise ValueError("invalid enum value")
            return dump_value(v, spec["enum"]["repr"], depth - 1)
        if "flags" in spec:
            iv = int(v)
            if iv < 0 or iv >= 2**64 or (iv & ~spec["flags"]):
                raise ValueError("invalid flags")
            return dict(type="integer", value=str(iv))
        if "variant" in spec:
            if type(v) is not dict or set(v) != {"tag", "value"} or v["tag"] not in spec["variant"]:
                raise ValueError("invalid variant")
            return dict(type="map", value=[
                ["tag", dict(type="string", value=v["tag"])],
                ["value", dump_value(v["value"], spec["variant"][v["tag"]], depth - 1)],
            ])
        raise ValueError("unsupported output type")
    if spec in _INT_RANGES:
        if type(v) is not int:
            raise ValueError("expected int")
        lo, hi = _INT_RANGES[spec]
        if not lo <= v <= hi:
            raise ConversionLimit("integer range")
        return dict(type="integer", value=str(v))
    if spec in ("f32", "f64"):
        if type(v) is not float or not math.isfinite(v):
            raise ValueError("finite float required")
        return dict(type="float", value=v)
    if spec == "boolean":
        if type(v) is not bool:
            raise ValueError("expected bool")
        return dict(type="boolean", value=v)
    if spec == "string":
        return dict(type="string", value=text(v))
    if spec == "bytes":
        if type(v) not in (bytes, bytearray):
            raise ValueError("expected bytes")
        if len(v) > MAX_BYTES:
            raise ConversionLimit("bytes limit")
        return dict(type="bytes", value=bytes(v))
    raise ValueError("unsupported output type")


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
        elif key == "generation" and 0 <= (n := load_value(value, "i64")) <= 0xFFFFFFFF:
            fields[key] = n
        elif key in {"authority_id", "authority_epoch", "domain_id", "domain_epoch", "owner_id", "id"}:
            s = load_value(value, "string")
            if not 1 <= len(s.encode()) <= 256:
                raise ValueError("invalid scope identity")
            fields[key] = s
        else:
            raise ValueError("invalid scope field")
    return fields


def resolve_attr_chain(root, dotted):
    obj = root
    for part in dotted.split("."):
        obj = getattr(obj, part)
    return obj


class Handler:
    def __init__(self, path, deployment):
        self.cleanup_failed = False
        self.deployment = deployment
        with open(path, "rb") as stream:
            data = stream.read(MAX_BYTES + 1)
        if not 1 <= len(data) <= MAX_BYTES:
            raise ValueError("exports limit")
        self.digest = hashlib.sha256(data).hexdigest()
        self.exports = {}
        self.scope = None
        self.objects = {}  # id -> (handle_dict, kind, obj, finalizer_name | None)
        rows = json.loads(data, object_pairs_hook=unique_pairs)
        if type(rows) is not list or not 1 <= len(rows) <= 4096:
            raise ValueError("expected nonempty exports")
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
            call_kind = row.get("call_kind", "call")
            expected_cls = None
            if "receiver_type" in row:
                expected_cls = resolve_attr_chain(module, row["receiver_type"])
                if not isinstance(expected_cls, type):
                    raise ValueError("receiver_type is not a class")
            if (row.get("finalizer") and call_kind == "construct" and expected_cls
                    and not callable(getattr(expected_cls, row["finalizer"], None))):
                raise ValueError("missing finalizer")
            if call_kind in ("method", "attr", "set_attr"):
                target = row["symbol"].split(".")[-1]
            else:
                target = resolve_attr_chain(module, row["symbol"])
                if not callable(target):
                    raise ValueError("export is not callable")
            self.exports[row["name"]] = (row, target, expected_cls)

    def describe(self):
        return self.digest, self.deployment

    def resolve_handle(self, handle, expected_kind=None):
        if type(handle) is not dict or type(handle.get("id")) is not str:
            raise ValueError("invalid handle")
        entry = self.objects.get(handle["id"])
        if entry is None or handle != entry[0]:
            raise ValueError("invalid handle")
        if expected_kind is not None and entry[1] != expected_kind:
            raise ValueError("handle kind mismatch")
        return entry[2]

    def _finalize(self, entries):
        for _, _, obj, name in entries:
            if name is not None and not finalize_resource(obj, name):
                self.cleanup_failed = True

    def _release(self, keys):
        self._finalize(self.objects.pop(k) for k in keys)
        if self.cleanup_failed:
            return failure("cleanup_unresolved", "resource finalization failed")
        return dict(type="null"), None, None

    def prepare(self, op, scope):
        if op["namespace"] == "snakepit.resource":
            return None, op, scope
        row, target, expected_cls = self.exports[op["name"]]
        if op["namespace"] != "python" or op["ref"] != row["ref"]:
            raise ValueError("unapproved export")
        roots = op["payload"]
        if roots["type"] != "slots":
            raise ValueError("expected named arguments")
        values = unique_pairs(roots["value"])

        seen, exclusive = set(), set()

        def lookup(h, expected_kind):
            key = h["id"]
            if key in exclusive or (rule.get("mode") in ("borrow_mut", "consume") and key in seen):
                raise ValueError("exclusive handle alias")
            seen.add(key)
            if rule.get("mode") in ("borrow_mut", "consume"):
                exclusive.add(key)
            if scope is None or scope != self.scope:
                raise ValueError("invalid scoped handle")
            return self.resolve_handle(h, expected_kind)

        args, options, consumed_ids = [], {}, []
        for rule in row["parameters"]:
            name, kind = rule["name"], rule["type"]
            if name not in values:
                if rule["required"] or rule.get("mode") in ("consume", "borrow_mut"):
                    raise ValueError("missing required argument")
                continue
            item = values.pop(name)
            if rule.get("nullable") and item == {"type": "null"}:
                value = None
            else:
                wire = kind.get("json_document",kind) if isinstance(kind,dict) else kind
                value = load_value(item, wire, lookup)
                if "min" in rule and not rule["min"] <= value <= rule["max"]:
                    raise ValueError("argument range")
                if rule.get("mode") == "consume":
                    consumed_ids.append(item["value"]["id"])
            if name in row["keywords"]:
                options[name] = value
            else:
                args.append(value)
        if values:
            raise ValueError("unknown argument")
        out_kind, _ = output_handle_kind(row["output"])
        if out_kind is not None:
            if scope is None or self.scope != scope:
                raise ValueError("invalid scope")
            if len(self.objects) - len(consumed_ids) >= _HANDLE_LIMIT:
                raise ValueError("handle capacity")
        return (row, target, expected_cls), (args, options, consumed_ids), scope

    def invoke(self, prepared, budget_ms):
        if self.cleanup_failed:
            return failure("cleanup_unresolved", "resource finalization failed")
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
                    self.resolve_handle(handle)
                    key = handle["id"]
                    if key in keys:
                        raise ValueError("duplicate release handle")
                    keys.append(key)
                return self._release(keys)
            if arg["name"] == "close_scope":
                receipt = self._release(list(self.objects))
                if not self.cleanup_failed:
                    self.scope = None
                return receipt
            raise ValueError("unknown control")
        row, target, expected_cls = binding
        args, options, consumed_ids = arg
        call_kind = row.get("call_kind", "call")
        try:
            if row.get("parameters") and isinstance(row["parameters"][0]["type"], dict) and "json_document" in row["parameters"][0]["type"]:
                value = args[0]
                check_integer_tokens(value.encode() if isinstance(value, str) else value)
            if "read_limit" in row:
                limit = row["read_limit"]
                with io.BytesIO(args[0]) as source, target(fileobj=source, mode="rb") as reader:
                    result = reader.read(limit + 1)
                    if len(result) > limit:
                        raise ConversionLimit("reader output limit")
            elif call_kind == "method":
                receiver, rest = args[0], args[1:]
                if expected_cls is not None and not isinstance(receiver, expected_cls):
                    raise ValueError("unexpected receiver instance")
                result = getattr(receiver, target)(*rest, **options)
            elif call_kind == "attr":
                receiver = args[0]
                if expected_cls is not None and not isinstance(receiver, expected_cls):
                    raise ValueError("unexpected receiver instance")
                result = getattr(receiver, target)
            elif call_kind == "set_attr":
                receiver = args[0]
                if expected_cls is not None and not isinstance(receiver, expected_cls):
                    raise ValueError("unexpected receiver instance")
                setattr(receiver, target, args[1])
                result = None
            else:
                result = target(*args, **options)
        except Exception as error:
            for cid in consumed_ids:
                self.objects.pop(cid, None)
            return failure("foreign_error", error, foreign=True)
        out_kind, out_optional = output_handle_kind(row["output"])
        try:
            if out_kind is not None:
                if result is None and out_optional:
                    return dict(type="null"), None, ("consume", consumed_ids) if consumed_ids else None
                if out_kind == "buffer" and (type(result) not in (bytes, bytearray) or len(result) > MAX_BYTES):
                    raise ValueError("expected a bounded buffer result")
                if call_kind in ("construct", "call") and expected_cls is not None and not isinstance(result, expected_cls):
                    raise ValueError("unexpected constructed instance")
            else:
                converted = dump_value(result, row["output"])
        except ConversionLimit as error:
            for cid in consumed_ids:
                self.objects.pop(cid, None)
            return failure("foreign_error", error, foreign=True)
        except (ValueError, TypeError, OverflowError) as error:
            for cid in consumed_ids:
                self.objects.pop(cid, None)
            return failure("invalid_foreign_result", error)
        if out_kind is not None:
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
                kind=out_kind,
                scope_id=scope["id"],
                scope_generation=scope["generation"],
            )
            if h["id"] in self.objects:
                raise ValueError("duplicate")
            entry = (h, out_kind, result, row.get("finalizer"))
            return dict(type="handle", value=h), None, ("put", (entry, consumed_ids))
        return converted, None, ("consume", consumed_ids) if consumed_ids else None

    def commit(self, staged):
        if staged[2] is None:
            return
        action, arg = staged[2]
        if action == "open":
            self.scope = arg
        elif action == "put":
            entry, consumed_ids = arg
            for cid in consumed_ids:
                self.objects.pop(cid, None)
            self.objects[entry[0]["id"]] = entry
        elif action == "consume":
            for cid in arg:
                self.objects.pop(cid, None)

    def abort(self, staged):
        if staged[2] is not None and staged[2][0] == "put":
            self._finalize([staged[2][1][0]])

    def close_all(self):
        self._release(list(self.objects))
        self.scope = None


if __name__ == "__main__":
    serve(lambda: Handler(sys.argv[1], sys.argv[2]))
