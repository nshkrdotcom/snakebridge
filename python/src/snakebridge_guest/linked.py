"""General reviewed named-slot runtime for Python guests (Phase 3)."""

import hashlib
import importlib
import io
import json
import math
import re
import secrets
import sys
import struct
from dataclasses import dataclass
from snakepit_guest.context import Complete, Unresolved, Refused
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
_MODES = frozenset(("copy", "borrow", "borrow_mut", "consume"))
_RULE_KEYS = frozenset(("name", "type", "required", "nullable", "min", "max", "mode", "kind", "passing"))


class ConversionLimit(ValueError):
    """A completed copy cannot be represented in the declared portable domain."""


def utf8_size(value, limit):
    """Count UTF-8 without allocating an encoded duplicate to find its size."""
    if type(value) is not str:
        raise ValueError("invalid text")
    if len(value) > limit:
        raise ConversionLimit("text limit")
    size = 0
    for char in value:
        point = ord(char)
        if 0xD800 <= point <= 0xDFFF:
            raise ValueError("invalid text")
        size += 1 if point < 0x80 else 2 if point < 0x800 else 3 if point < 0x10000 else 4
        if size > limit:
            raise ConversionLimit("text limit")
    return size


def text(value, limit=MAX_BYTES):
    utf8_size(value, limit)
    return value


@dataclass(slots=True)
class Budget:
    """One operation's cumulative PG3 semantic budget, charged before growth."""
    nodes: int = MAX_NODES
    bytes: int = MAX_BYTES
    max_depth: int = 32

    def node(self, depth, payload=0):
        if depth > self.max_depth or self.nodes < 1:
            raise ConversionLimit("structure limit")
        self.nodes -= 1
        self.payload(payload)

    def payload(self, size):
        if size < 0 or size > self.bytes:
            raise ConversionLimit("byte limit")
        self.bytes -= size

    def string(self, value, depth, *, key=False):
        if key:
            self.node(depth)
        self.payload(utf8_size(value, self.bytes))
        return value

    def children(self, count):
        if count < 0 or count > self.nodes:
            raise ConversionLimit("structure limit")


def binary32(value):
    if type(value) is not float or not math.isfinite(value):
        raise ValueError("finite float required")
    try:
        rounded = struct.unpack("!f", struct.pack("!f", value))[0]
    except OverflowError:
        raise ValueError("binary32 overflow") from None
    if not math.isfinite(rounded):
        raise ValueError("binary32 overflow")
    return rounded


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
    required = {"parameters", "name", "source_sha256", "library", "symbol",
                "output", "language", "binding_id", "ref"}
    optional = {"read_limit", "sources", "call_kind", "receiver_type", "finalizer"}
    if type(row) is not dict or set(row) - optional != required:
        raise ValueError("invalid export")
    if "read_limit" in row and (type(row["read_limit"]) is not int or
            not 1 <= row["read_limit"] <= MAX_BYTES or row["output"] != "bytes"):
        raise ValueError("invalid bounded reader")
    rules = row["parameters"]
    call_kind = row.get("call_kind", "call")
    if (row["language"] != "python" or not text(row["name"], 256)
            or call_kind not in _CALL_KINDS
            or type(row["library"]) is not str or len(row["library"]) > 256 or not _MODULE.fullmatch(row["library"])
            or type(row["symbol"]) is not str or len(row["symbol"]) > 256 or not _SYMBOL.fullmatch(row["symbol"])
            or type(rules) is not list or len(rules) > 64):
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
        if type(rule) is not dict or not set(rule).issubset(_RULE_KEYS) or not {"name", "type", "required", "nullable", "mode", "kind", "passing"}.issubset(rule):
            raise ValueError("invalid parameter")
        name, kind = rule["name"], rule["type"]
        if (type(name) is not str or not _IDENT.fullmatch(name)
                or name in names or type(rule["required"]) is not bool
                or not valid_type_spec(kind)):
            raise ValueError("invalid slot")
        parameter_kind, passing = rule["kind"], rule["passing"]
        if parameter_kind not in ("positional_only", "positional_or_keyword", "keyword_only"):
            raise ValueError("invalid parameter kind")
        if passing == "receiver":
            if names or call_kind not in ("method", "attr", "set_attr") or not rule["required"]:
                raise ValueError("invalid receiver")
        elif passing != ("positional" if parameter_kind == "positional_only" else "keyword"):
            raise ValueError("invalid parameter passing")
        if "nullable" in rule and type(rule["nullable"]) is not bool:
            raise ValueError("invalid nullable")
        if "min" in rule or "max" in rule:
            if not ("min" in rule and "max" in rule) or kind not in _INT_RANGES:
                raise ValueError("invalid bounds")
            lo_lim, hi_lim = _INT_RANGES[kind]
            if (type(rule["min"]) is not int or type(rule["max"]) is not int
                    or not lo_lim <= rule["min"] <= rule["max"] <= hi_lim):
                raise ValueError("invalid bounds")
        if rule["mode"] not in _MODES or (rule["mode"] != "copy" and not (type(kind) is dict and "handle" in kind)):
            raise ValueError("invalid handle mode")
        if type(kind) is dict and "handle" in kind and rule["mode"] == "copy":
            raise ValueError("handle requires ownership mode")
        names.append(name)
    out = row["output"]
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
            or type(ref) is not dict or set(ref) != {"operation_id", "interface_hash"}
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


def _tag(value, expected):
    if type(value) is not dict or set(value) != {"type", "value"} or value["type"] != expected:
        raise ValueError("invalid " + expected)
    return value["value"]


def _convert(value, spec, encode, budget, depth, resolve_handle=None):
    # Option/enum are semantic projections, not additional PG3 nodes.
    if type(spec) is dict and "option" in spec:
        if (encode and value is None) or (not encode and value == {"type": "null"}):
            return _convert(None if encode else value, "unit", encode, budget, depth)
        return _convert(value, spec["option"], encode, budget, depth, resolve_handle)
    if type(spec) is dict and "enum" in spec:
        result = _convert(value, spec["enum"]["repr"], encode, budget, depth, resolve_handle)
        native = value if encode else result
        if native not in spec["enum"]["values"]:
            raise ValueError("invalid enum value")
        return result
    if type(spec) is dict and "json_document" in spec:
        return _convert(value, spec["json_document"], encode, budget, depth, resolve_handle)
    if spec in ("json", "dynamic"):
        return _dynamic(value, encode, budget, depth, spec == "dynamic")
    budget.node(depth)
    if spec == "unit":
        if (encode and value is not None) or (not encode and value != {"type": "null"}):
            raise ValueError("expected unit")
        return {"type": "null"} if encode else None
    if type(spec) is dict:
        if "handle" in spec:
            if encode or resolve_handle is None:
                raise ValueError("invalid handle")
            return resolve_handle(_tag(value, "handle"), spec["handle"])
        if "list" in spec or "tuple" in spec:
            native = value if encode else _tag(value, "list")
            valid = type(native) is list if "list" in spec else type(native) in (tuple, list)
            if not valid:
                raise ValueError("expected sequence")
            types = spec.get("tuple")
            if types is not None and len(native) != len(types):
                raise ValueError("tuple arity")
            budget.children(len(native))
            result = [_convert(item, types[i] if types is not None else spec["list"], encode,
                               budget, depth + 1, resolve_handle) for i, item in enumerate(native)]
            if encode:
                return {"type": "list", "value": result}
            return tuple(result) if types is not None else result
        if "map" in spec or "record" in spec or "variant" in spec:
            if encode:
                if type(value) is not dict:
                    raise ValueError("expected map")
                pairs = value.items()
                count = len(value)
            else:
                pairs = _tag(value, "map")
                if type(pairs) is not list:
                    raise ValueError("expected map")
                count = len(pairs)
            budget.children(count * 2)
            # Only charge-bounded keys enter the shadow map or sort buffer.
            fields = {}
            for pair in pairs:
                if not isinstance(pair, (list, tuple)) or len(pair) != 2:
                    raise ValueError("invalid map pair")
                key, item = pair
                budget.string(key, depth + 1, key=True)
                if key in fields:
                    raise ValueError("duplicate field")
                fields[key] = item
            rules = {f["name"]: f for f in spec.get("record", [])}
            if "record" in spec:
                if fields.keys() - rules.keys() or any(f["required"] and name not in fields for name, f in rules.items()):
                    raise ValueError("record fields")
            if "variant" in spec:
                if set(fields) != {"tag", "value"}:
                    raise ValueError("variant fields")
                name = fields["tag"] if encode else _tag(fields["tag"], "string")
                if type(name) is not str or name not in spec["variant"]:
                    raise ValueError("unknown variant tag")
                types = {"tag": "string", "value": spec["variant"][name]}
            else:
                types = {key: rules[key]["type"] if rules else spec["map"] for key in fields}
            converted = {key: _convert(item, types[key], encode, budget, depth + 1, resolve_handle)
                         for key, item in fields.items()}
            return {"type": "map", "value": [[key, converted[key]] for key in sorted(converted)]} if encode else converted
        if "flags" in spec:
            native = value if encode else _integer(_tag(value, "integer"), "u64")
            if type(native) is not int or native < 0 or native >= 2**64 or native & ~spec["flags"]:
                raise ValueError("invalid flags")
            budget.payload(8)
            return {"type": "integer", "value": str(native)} if encode else native
        raise ValueError("unsupported type")
    if spec in _INT_RANGES:
        native = value if encode else _integer(_tag(value, "integer"), spec)
        lo, hi = _INT_RANGES[spec]
        if type(native) is not int or not lo <= native <= hi:
            raise ValueError("integer range")
        budget.payload(8)
        return {"type": "integer", "value": str(native)} if encode else native
    if spec in ("f32", "f64"):
        native = value if encode else _tag(value, "float")
        if type(native) is not float or not math.isfinite(native):
            raise ValueError("finite float required")
        native = binary32(native) if spec == "f32" else native
        budget.payload(8)
        return {"type": "float", "value": native} if encode else native
    if spec == "boolean":
        native = value if encode else _tag(value, "boolean")
        if type(native) is not bool:
            raise ValueError("expected bool")
        budget.payload(1)
        return {"type": "boolean", "value": native} if encode else native
    if spec == "string":
        native = value if encode else _tag(value, "string")
        budget.string(native, depth)
        return {"type": "string", "value": native} if encode else native
    if spec == "bytes":
        native = value if encode else _tag(value, "bytes")
        if type(native) not in ((bytes, bytearray) if encode else (bytes,)):
            raise ValueError("expected bytes")
        budget.payload(len(native))
        return {"type": "bytes", "value": bytes(native)} if encode else native
    raise ValueError("unsupported type")


def _integer(value, spec):
    if type(value) is not str or not 1 <= len(value) <= 20:
        raise ValueError("invalid integer")
    native = int(value)
    if str(native) != value or not _INT_RANGES[spec][0] <= native <= _INT_RANGES[spec][1]:
        raise ValueError("integer range")
    return native


def _dynamic(value, encode, budget, depth, dynamic):
    if encode:
        if value is None:
            return _convert(value, "unit", True, budget, depth)
        if type(value) is bool:
            return _convert(value, "boolean", True, budget, depth)
        if type(value) is int:
            if not -(2**63) <= value < 2**63:
                raise ConversionLimit("dynamic integer range")
            return _convert(value, "i64", True, budget, depth)
        if type(value) is float:
            return _convert(value, "f64", True, budget, depth)
        if type(value) is str:
            return _convert(value, "string", True, budget, depth)
        if dynamic and type(value) in (bytes, bytearray):
            return _convert(value, "bytes", True, budget, depth)
        seq = isinstance(value, (list, tuple)) if dynamic else type(value) is list
        mapping = isinstance(value, dict) if dynamic else type(value) is dict
        if not seq and not mapping:
            raise ValueError("out of copied domain")
        budget.node(depth)
        budget.children(len(value) * (2 if mapping else 1))
        if seq:
            result = [_dynamic(item, True, budget, depth + 1, dynamic) for item in value]
            return {"type": "list", "value": result}
        pairs = []
        for key, item in value.items():
            budget.string(key, depth + 1, key=True)
            pairs.append([key, _dynamic(item, True, budget, depth + 1, dynamic)])
        pairs.sort(key=lambda pair: pair[0])
        return {"type": "map", "value": pairs}
    if value == {"type": "null"}:
        return _convert(value, "unit", False, budget, depth)
    if type(value) is not dict or set(value) != {"type", "value"}:
        raise ValueError("invalid copied value")
    kind, data = value["type"], value["value"]
    scalar = {"integer": "i64", "float": "f64", "string": "string", "boolean": "boolean"}
    if dynamic:
        scalar["bytes"] = "bytes"
    if kind in scalar:
        return _convert(value, scalar[kind], False, budget, depth)
    if kind not in ("list", "map") or type(data) is not list:
        raise ValueError("out of copied domain")
    budget.node(depth)
    budget.children(len(data) * (2 if kind == "map" else 1))
    if kind == "list":
        return [_dynamic(item, False, budget, depth + 1, dynamic) for item in data]
    result = {}
    for pair in data:
        if type(pair) is not list or len(pair) != 2:
            raise ValueError("invalid pair")
        key, item = pair
        budget.string(key, depth + 1, key=True)
        if key in result:
            raise ValueError("duplicate field")
        result[key] = _dynamic(item, False, budget, depth + 1, dynamic)
    return result


def json_value(value, *, encode, depth=0, budget=None):
    return _dynamic(value, encode, budget if budget is not None else Budget(), depth, False)


def dynamic_value(value, *, encode, depth=0, budget=None):
    return _dynamic(value, encode, budget if budget is not None else Budget(), depth, True)


def load_value(value, spec, resolve_handle=None, depth=32, budget=None):
    return _convert(value, spec, False, budget if budget is not None else Budget(), 32 - depth, resolve_handle)


def dump_value(value, spec, depth=32, budget=None):
    return _convert(value, spec, True, budget if budget is not None else Budget(), 32 - depth)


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
    def __init__(self, path, context):
        self.cleanup_failed = False
        self.context = context
        self.deployment = context.deployment_sha256
        self._close_result = None
        self._retired = set()
        self._object_limit = min(_HANDLE_LIMIT, context.limits["live_handles"])
        self._active = None
        self._finished = None
        self._input_budget = (context.limits["value_nodes"], context.limits["value_bytes"], context.limits["value_depth"])
        self._value_depth = context.limits["value_depth"]
        if context.access_profile != "contract_bound":
            raise ValueError("linked handler requires contract_bound")
        with open(path, "rb") as stream:
            data = stream.read(MAX_BYTES + 1)
        if not 1 <= len(data) <= MAX_BYTES:
            raise ValueError("exports limit")
        self.digest = hashlib.sha256(data).hexdigest()
        if self.digest != context.release_id:
            raise ValueError("export release mismatch")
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

    def resolve_handle(self, handle, expected_kind=None):
        if type(handle) is not dict or type(handle.get("id")) is not str:
            raise ValueError("invalid handle")
        entry = self.objects.get(handle["id"])
        if entry is None or handle != entry[0] or handle["id"] in getattr(self, "_retired", ()):
            raise ValueError("invalid handle")
        if expected_kind is not None and entry[1] != expected_kind:
            raise ValueError("handle kind mismatch")
        return entry[2]

    def _finalize(self, entries):
        for handle, _, obj, name in entries:
            if name is not None and not finalize_resource(obj, name):
                self.cleanup_failed = True
        return Unresolved("finalizer_failed") if self.cleanup_failed else Complete()

    def _release(self, keys):
        # Revocation precedes foreign code. Failed entries remain charged and
        # inaccessible; no later close repeats their destructive finalizer.
        retired = getattr(self, "_retired", None)
        if retired is None:
            retired = self._retired = set()
        for key in keys:
            if key in retired:
                self.cleanup_failed = True
                continue
            entry = self.objects[key]
            retired.add(key)
            _, _, obj, name = entry
            if name is not None and not finalize_resource(obj, name):
                self.cleanup_failed = True
            else:
                self.objects.pop(key)
                retired.remove(key)
        if self.cleanup_failed:
            return failure("cleanup_unresolved", "resource finalization failed")
        return dict(type="null"), None, None

    def prepare(self, op, scope):
        try:
            if getattr(self, "_close_result", None) is not None or getattr(self, "_active", None) is not None or self.cleanup_failed:
                raise ValueError("handler unavailable")
            return self._prepare(op, scope)
        except (ValueError, TypeError, KeyError, OverflowError) as error:
            raise Refused(failure("invalid_arguments", error)[1]) from None

    def _prepare(self, op, scope):
        if op["namespace"] == "snakepit.resource":
            self._prepare_resource(op, scope)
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
        budget = Budget(*getattr(self, "_input_budget", (MAX_NODES, MAX_BYTES)))
        # The envelope owns names and handle roots. Share one budget across copied values.
        positional_hole = False
        for rule in row["parameters"]:
            name, kind = rule["name"], rule["type"]
            if name not in values:
                if rule["required"] or rule.get("mode") in ("consume", "borrow_mut"):
                    raise ValueError("missing required argument")
                if rule["passing"] == "positional":
                    positional_hole = True
                continue
            if positional_hole and rule["passing"] == "positional":
                raise ValueError("positional hole")
            item = values.pop(name)
            if rule.get("nullable") and item == {"type": "null"}:
                budget.node(0)
                value = None
            elif isinstance(kind, dict) and "handle" in kind:
                value = lookup(_tag(item, "handle"), kind["handle"])
            else:
                wire = kind.get("json_document",kind) if isinstance(kind,dict) else kind
                value = load_value(item, wire, lookup, budget=budget)
                if isinstance(kind, dict) and "json_document" in kind:
                    check_integer_tokens(value.encode() if isinstance(value, str) else value)
                if "min" in rule and not rule["min"] <= value <= rule["max"]:
                    raise ValueError("argument range")
            if rule.get("mode") == "consume":
                consumed_ids.append(item["value"]["id"])
            if rule["passing"] == "keyword":
                # Native vectorcall implementations may compare keyword names by identity.
                # Intern only the bounded, reviewed names from the export.
                options[sys.intern(name)] = value
            else:
                args.append(value)
        if values:
            raise ValueError("unknown argument")
        out_kind, _ = output_handle_kind(row["output"])
        if out_kind is not None:
            if scope is None or self.scope != scope:
                raise ValueError("invalid scope")
            if len(self.objects) - len(consumed_ids) >= getattr(self, "_object_limit", _HANDLE_LIMIT):
                raise ValueError("handle capacity")
        return (row, target, expected_cls), (args, options, consumed_ids), scope

    def _prepare_resource(self, operation, scope):
        name = operation["name"]
        if name == "open_scope":
            if self.scope is not None or scope is not None:
                raise ValueError("scope already open")
            proposed = open_scope(operation["payload"])
            context = self.context
            if (any(proposed[name] != context.fence[name] for name in ("authority_id", "authority_epoch", "domain_epoch"))
                    or proposed["domain_id"] != context.fence["worker_id"]):
                raise ValueError("scope fence mismatch")
            if context.limits["scopes"] < 1:
                raise ValueError("scope capacity")
            return "open", proposed
        if self.scope is None or scope != self.scope:
            raise ValueError("invalid scope")
        if name == "close_scope":
            return "close", None
        if name != "release":
            raise ValueError("unknown control")
        payload = operation["payload"]
        limit = min(_HANDLE_LIMIT, getattr(self, "context", None).limits["release_batch_handles"]) if getattr(self, "context", None) is not None else _HANDLE_LIMIT
        if (type(payload) is not dict or set(payload) != {"type", "value"}
                or payload["type"] != "list" or type(payload["value"]) is not list
                or len(payload["value"]) > limit):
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
        return "release", keys

    def invoke(self, prepared, budget_ms):
        if getattr(self, "_active", None) is not None:
            raise Refused(failure("handler_unavailable", "unsettled result")[1])
        result = self._invoke(prepared, budget_ms)
        if result[2] is not None:
            self._active = result
        return result

    def _invoke(self, prepared, budget_ms):
        if self.cleanup_failed:
            return failure("cleanup_unresolved", "resource finalization failed")
        binding, arg, scope = prepared
        if binding is None:
            # Also protect direct callers of this internal semantic entry. Every
            # batch is checked before the first finalizer or revocation.
            try:
                action, argument = self._prepare_resource(arg, scope)
            except (ValueError, TypeError, KeyError) as error:
                raise Refused(failure("invalid_arguments", error)[1]) from None
            if action == "open":
                return arg["payload"], None, ("open", argument)
            if action == "release":
                return self._release(argument)
            receipt = self._release(list(self.objects))
            if not self.cleanup_failed:
                self.scope = None
            return receipt
        row, target, expected_cls = binding
        args, options, consumed_ids = arg
        call_kind = row.get("call_kind", "call")
        out_kind, out_optional = output_handle_kind(row["output"])
        reservation = None
        if out_kind is not None:
            if scope is None or self.scope != scope or len(self.objects) - len(consumed_ids) >= getattr(self, "_object_limit", _HANDLE_LIMIT):
                raise Refused(failure("resource_limit", "resource capacity or scope")[1])
            try:
                identity = secrets.token_hex(16)
            except Exception:
                raise Refused(failure("resource_limit", "identity unavailable")[1]) from None
            if identity in self.objects or identity in getattr(self, "_retired", ()):
                raise Refused(failure("resource_limit", "identity collision")[1])
            reservation = {k: scope[k] for k in ("owner_id", "authority_id", "authority_epoch", "domain_id", "domain_epoch")}
            reservation.update(id=identity, kind=out_kind, scope_id=scope["id"], scope_generation=scope["generation"])
        # Removal is part of invocation, before a consuming call. Commit never
        # runs a foreign destructor or revives a consumed identity.
        consumed = [self.objects.pop(cid) for cid in consumed_ids]
        try:
            if "read_limit" in row:
                limit = row["read_limit"]
                with io.BytesIO(options["fileobj"]) as source, target(fileobj=source, mode="rb") as reader:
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
        del consumed
        try:
            if out_kind is not None:
                if result is None and out_optional:
                    return dict(type="null"), None, None
                if out_kind == "buffer" and (type(result) not in (bytes, bytearray) or len(result) > MAX_BYTES):
                    raise ValueError("expected a bounded buffer result")
                if call_kind in ("construct", "call") and expected_cls is not None and not isinstance(result, expected_cls):
                    raise ValueError("unexpected constructed instance")
            else:
                converted = dump_value(result, row["output"], budget=Budget(*getattr(self, "_input_budget", (MAX_NODES, MAX_BYTES))))
        except ConversionLimit as error:
            for cid in consumed_ids:
                self.objects.pop(cid, None)
            return failure("foreign_error", error, foreign=True)
        except (ValueError, TypeError, OverflowError) as error:
            for cid in consumed_ids:
                self.objects.pop(cid, None)
            failed = failure("invalid_foreign_result", error)
            if out_kind is not None:
                entry = (reservation, out_kind, result, row.get("finalizer"))
                return failed[0], failed[1], ("put", (entry, []))
            return failed
        if out_kind is not None:
            entry = (reservation, out_kind, result, row.get("finalizer"))
            return dict(type="handle", value=reservation), None, ("put", (entry, []))
        return converted, None, None

    def commit(self, staged):
        if staged[2] is None or (getattr(self, "_finished", None) is not None and self._finished[0] is staged):
            return
        if staged is not getattr(self, "_active", None):
            raise ValueError("invalid stage")
        action, arg = staged[2]
        if action == "open":
            self.scope = arg
        elif action == "put":
            entry, _ = arg
            self.objects[entry[0]["id"]] = entry
        else:
            raise ValueError("invalid stage action")
        self._active = None
        self._finished = (staged, Complete())

    def abort(self, staged):
        finished = getattr(self, "_finished", None)
        if finished is not None and finished[0] is staged:
            return finished[1]
        if staged[2] is None:
            return Unresolved("finalizer_failed") if self.cleanup_failed else Complete()
        if staged is not getattr(self, "_active", None):
            return Unresolved("handler_invalid")
        result = Unresolved("finalizer_failed") if self.cleanup_failed else Complete()
        if staged[2][0] == "put":
            entry = staged[2][1][0]
            result = self._finalize([entry])
            if isinstance(result, Unresolved):
                key = entry[0]["id"]
                self.objects[key] = entry
                if not hasattr(self, "_retired"):
                    self._retired = set()
                self._retired.add(key)
        self._active = None
        self._finished = (staged, result)
        return result

    def close_all(self):
        cached = getattr(self, "_close_result", None)
        if cached is not None:
            return cached
        active = getattr(self, "_active", None)
        if active is not None:
            self.abort(active)
        self._release(list(self.objects))
        result = Unresolved("finalizer_failed") if self.cleanup_failed else Complete()
        if isinstance(result, Complete):
            self.scope = None
        self._close_result = result
        return result


if __name__ == "__main__":
    from .launch import main
    raise SystemExit(main())
