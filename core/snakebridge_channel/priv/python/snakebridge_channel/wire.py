"""Schema-1 JSON envelope and Snakepit Core's bounded tagged values.

The canonical protobuf schema is in Snakepit. This is its Python adapter, not a
parallel protocol authority. No sockets, interpreter imports or object methods
are invoked by this module.
"""
import base64
import binascii
from dataclasses import asdict
import json
import math
import re

from snakebridge_guest import Bytes, Extension, Handle, GuestError, validate
from snakebridge_guest.values import identifier
from . import MAX_FRAME_BYTES, PROTOCOL

MAX_JSON_DEPTH = 128
MAX_VALUE_BYTES = 1_048_576
MAX_INTEGER_BYTES = 4096
MAX_BUDGET_MS = 86_400_000
_DECIMAL = re.compile(r"-?(?:0|[1-9][0-9]*)\Z", re.ASCII)
_SCOPE_IDS = ("authority_id", "authority_epoch", "domain_id", "domain_epoch", "id", "owner_id")
_HANDLE_FIELDS = tuple(Handle.__dataclass_fields__)


class WireError(ValueError):
    def __init__(self, code="invalid_frame"):
        self.code = code
        super().__init__(code)


def decimal_encode(value):
    """Bounded arbitrary integer conversion without changing global Python limits."""
    sign = "-" if value < 0 else ""
    value = abs(value)
    if value == 0:
        return "0"
    chunks = []
    while value:
        value, chunk = divmod(value, 1_000_000_000)
        chunks.append(chunk)
    return sign + str(chunks[-1]) + "".join(f"{chunk:09d}" for chunk in reversed(chunks[:-1]))


def decimal_decode(value):
    if type(value) is not str or len(value) > MAX_INTEGER_BYTES or value == "-0" or not _DECIMAL.fullmatch(value):
        raise WireError("invalid_integer")
    negative = value.startswith("-")
    digits = value[1:] if negative else value
    number = 0
    for index in range(0, len(digits), 1000):
        part = digits[index:index + 1000]
        number = number * (10 ** len(part)) + int(part)
    return -number if negative else number


def frame_size(body_bytes):
    # Uncompressed gRPC prefix (5), protocol tag/value (2), bytes tag (1),
    # protobuf body length varint, then body. protocol is always one.
    if type(body_bytes) is not int or body_bytes < 0:
        raise WireError("frame_limit")
    if body_bytes == 0:
        return 7  # proto3 omits the default empty bytes field
    return 8 + max(1, (body_bytes.bit_length() + 6) // 7) + body_bytes


def _scan_json(body):
    depth = 0
    quoted = False
    escaped = False
    for char in body:
        if quoted:
            if escaped:
                escaped = False
            elif char == 92:
                escaped = True
            elif char == 34:
                quoted = False
        elif char == 34:
            quoted = True
        elif char in (91, 123):
            depth += 1
            if depth > MAX_JSON_DEPTH:
                raise WireError("json_depth")
        elif char in (93, 125):
            depth -= 1
            if depth < 0:
                raise WireError("invalid_json")
    if quoted or depth:
        raise WireError("invalid_json")


def _pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise WireError("duplicate_json_key")
        result[key] = value
    return result


def _structural_integer(value):
    if len(value) > 20:
        raise WireError("invalid_integer")
    number = decimal_decode(value)
    if not -(2**63) <= number < 2**64:
        raise WireError("invalid_integer")
    return number


def _finite_float(value):
    if len(value) > 64:
        raise WireError("invalid_float")
    number = float(value)
    if not math.isfinite(number):
        raise WireError("nonfinite_float")
    return number


def _invalid_constant(_value):
    raise WireError("nonfinite_float")


def decode_body(body, *, maximum=MAX_FRAME_BYTES):
    if type(body) is not bytes or frame_size(len(body)) > maximum:
        raise WireError("frame_limit")
    _scan_json(body)
    try:
        result = json.loads(body.decode("utf-8"), object_pairs_hook=_pairs,
                            parse_int=_structural_integer, parse_float=_finite_float,
                            parse_constant=_invalid_constant)
    except (ValueError, UnicodeError, RecursionError) as error:
        raise WireError("invalid_json") from error
    if type(result) is not dict:
        raise WireError("invalid_envelope")
    return result


def _json(value, depth=0):
    if depth > MAX_JSON_DEPTH:
        raise WireError("json_depth")
    if value is None:
        return "null"
    if type(value) is bool:
        return "true" if value else "false"
    if type(value) is int:
        return decimal_encode(value)
    if type(value) is float:
        if not math.isfinite(value):
            raise WireError("nonfinite_float")
        return json.dumps(value, allow_nan=False)
    if type(value) is str:
        return json.dumps(value, ensure_ascii=False)
    if type(value) is list:
        return "[" + ",".join(_json(item, depth + 1) for item in value) + "]"
    if type(value) is dict and all(type(key) is str for key in value):
        return "{" + ",".join(_json(key, depth + 1) + ":" + _json(item, depth + 1)
                                for key, item in value.items()) + "}"
    raise WireError("invalid_json_value")


def encode_body(value, *, maximum=MAX_FRAME_BYTES):
    try:
        body = _json(value).encode("utf-8")
    except (UnicodeError, RecursionError) as error:
        raise WireError("invalid_json") from error
    if frame_size(len(body)) > maximum:
        raise WireError("frame_limit")
    return body


def encode_value(value, **limits):
    try:
        validate(value, **limits)
    except (GuestError, UnicodeError) as error:
        raise WireError("invalid_value") from error
    return _encode_value(value)


def _encode_value(value):
    if value is None:
        return {"type": "null"}
    if type(value) is bool:
        return {"type": "boolean", "value": value}
    if type(value) is int:
        return {"type": "integer", "value": decimal_encode(value)}
    if type(value) is float:
        return {"type": "float", "value": value}
    if type(value) is str:
        return {"type": "string", "value": value}
    if type(value) is Bytes:
        return {"type": "bytes", "value": base64.b64encode(value.data).decode("ascii")}
    if type(value) is Handle:
        return {"type": "handle", "value": asdict(value)}
    if type(value) is Extension:
        return {"type": "extension", "namespace": value.namespace, "name": value.name,
                "value": _encode_value(value.value)}
    if type(value) is list:
        return {"type": "list", "value": [_encode_value(item) for item in value]}
    return {"type": "map", "value": [[key, _encode_value(value[key])] for key in sorted(value)]}


def decode_value(value, *, max_depth=32, max_items=10_000, max_bytes=MAX_VALUE_BYTES):
    budget = [max_items, max_bytes]

    def charge(depth, size=0):
        budget[0] -= 1
        budget[1] -= size
        if depth > max_depth or min(budget) < 0:
            raise WireError("value_limit")

    def decode(node, depth):
        if type(node) is not dict or type(node.get("type")) is not str:
            raise WireError("invalid_value")
        kind = node["type"]
        expected = {"type"} if kind == "null" else {"type", "value"}
        if kind == "extension":
            expected |= {"namespace", "name"}
        if set(node) != expected:
            raise WireError("invalid_value")
        item = node.get("value")
        if kind == "null":
            charge(depth)
            return None
        if kind == "boolean" and type(item) is bool:
            charge(depth, 1)
            return item
        if kind == "integer" and type(item) is str:
            charge(depth, len(item))
            return decimal_decode(item)
        if kind == "float" and type(item) is float and math.isfinite(item):
            charge(depth, 8)
            return item
        if kind == "string" and type(item) is str:
            charge(depth, len(item.encode("utf-8")))
            return item
        if kind == "bytes" and type(item) is str:
            if len(item) > (max(0, budget[1]) * 4 // 3) + 4:
                raise WireError("value_limit")
            try:
                raw = base64.b64decode(item, validate=True)
            except (ValueError, binascii.Error) as error:
                raise WireError("invalid_bytes") from error
            if base64.b64encode(raw).decode("ascii") != item:
                raise WireError("invalid_bytes")
            charge(depth, len(raw))
            return Bytes(raw)
        if kind == "extension" and identifier(node["namespace"]) and identifier(node["name"]):
            charge(depth, len(node["namespace"].encode()) + len(node["name"].encode()))
            return Extension(node["namespace"], node["name"], decode(item, depth + 1))
        if kind == "list" and type(item) is list:
            charge(depth)
            if len(item) > budget[0]:
                raise WireError("value_limit")
            return [decode(child, depth + 1) for child in item]
        if kind == "map" and type(item) is list:
            charge(depth)
            result = {}
            if 2 * len(item) > budget[0]:
                raise WireError("value_limit")
            for pair in item:
                if type(pair) is not list or len(pair) != 2 or type(pair[0]) is not str or pair[0] in result:
                    raise WireError("invalid_map")
                charge(depth + 1, len(pair[0].encode("utf-8")))
                result[pair[0]] = decode(pair[1], depth + 1)
            return result
        if kind == "handle" and type(item) is dict and set(item) == set(_HANDLE_FIELDS):
            handle = Handle(**item)
            try:
                validate(handle, max_depth=max_depth - depth, max_items=budget[0], max_bytes=budget[1])
            except GuestError as error:
                raise WireError("invalid_handle") from error
            # Core counts a handle as its flat map, including key nodes/bytes.
            charge(depth)
            for key, field in item.items():
                charge(depth + 1, len(key))
                charge(depth + 1, len(field.encode()) if type(field) is str else len(decimal_encode(field)))
            return handle
        raise WireError("invalid_value")

    try:
        return decode(value, 0)
    except (UnicodeError, TypeError, KeyError) as error:
        raise WireError("invalid_value") from error


def _identity(value):
    try:
        valid = identifier(value)
    except UnicodeError:
        valid = False
    if not valid:
        raise WireError("invalid_identity")
    return value


def _trace(trace, encode):
    if type(trace) is not dict or set(trace) != {"trace_id", "span_id", "parent_span_id", "metadata"}:
        raise WireError("invalid_trace")
    parent = trace["parent_span_id"]
    if parent is not None:
        _identity(parent)
    function = encode_value if encode else decode_value
    metadata = function(trace["metadata"], max_depth=4, max_items=64, max_bytes=4096)
    if not encode and type(metadata) is not dict:
        raise WireError("invalid_trace")
    if encode and type(trace["metadata"]) is not dict:
        raise WireError("invalid_trace")
    return dict(trace_id=_identity(trace["trace_id"]), span_id=_identity(trace["span_id"]),
                parent_span_id=parent, metadata=metadata)


def _scope(scope, encode):
    if scope is None:
        return None
    if type(scope) is not dict or set(scope) != set(_SCOPE_IDS) | {"generation", "pool"}:
        raise WireError("invalid_scope")
    result = {key: _identity(scope[key]) for key in _SCOPE_IDS}
    generation = scope["generation"]
    if type(generation) is not int or not 0 <= generation <= 2**32 - 1:
        raise WireError("invalid_scope")
    function = encode_value if encode else decode_value
    pool = function(scope["pool"], max_depth=4, max_items=64, max_bytes=4096)
    if (encode and scope["pool"] is not None and type(scope["pool"]) is not dict) or (
            not encode and pool is not None and type(pool) is not dict):
        raise WireError("invalid_scope")
    result.update(generation=generation, pool=pool)
    return result


def _request(request, encode):
    if type(request) is not dict or set(request) != {"request_id", "attempt_id", "budget_ms", "operation", "trace", "scope"}:
        raise WireError("invalid_request")
    operation = request["operation"]
    if type(operation) is not dict or set(operation) != {"namespace", "name", "ref", "payload"}:
        raise WireError("invalid_operation")
    if type(request["budget_ms"]) is not int or not 0 < request["budget_ms"] <= MAX_BUDGET_MS:
        raise WireError("invalid_budget")
    ref = operation["ref"]
    if ref is not None:
        if type(ref) is not dict or set(ref) != {"operation_id", "interface_id"}:
            raise WireError("invalid_operation_ref")
        ref = {key: _identity(value) for key, value in ref.items()}
    function = encode_value if encode else decode_value
    return dict(request_id=_identity(request["request_id"]), attempt_id=_identity(request["attempt_id"]),
        budget_ms=request["budget_ms"], trace=_trace(request["trace"], encode), scope=_scope(request["scope"], encode),
        operation=dict(namespace=_identity(operation["namespace"]), name=_identity(operation["name"]),
                       ref=ref, payload=function(operation["payload"])))


def encode_request(request):
    return _request(request, True)


def decode_request(request):
    return _request(request, False)


def _outcome(outcome, encode):
    if type(outcome) is not dict or set(outcome) != {"status", "request_id", "attempt_id", "trace", "value", "error", "worker"}:
        raise WireError("invalid_outcome")
    if outcome["status"] not in ("rejected", "completed", "unknown"):
        raise WireError("invalid_outcome")
    function = encode_value if encode else decode_value
    error = outcome["error"]
    if error is not None:
        if type(error) is not dict or set(error) != {"code", "message", "details"} or type(error["message"]) is not str or len(error["message"].encode()) > 4096:
            raise WireError("invalid_error")
        error = dict(code=_identity(error["code"]), message=error["message"], details=function(error["details"]))
    value = function(outcome["value"])
    decoded_value = outcome["value"] if encode else value
    if (error is None and outcome["status"] != "completed") or (error is not None and decoded_value is not None):
        raise WireError("invalid_outcome")
    worker = outcome["worker"]
    if type(worker) is not dict or set(worker) != {"worker_id", "incarnation_id"}:
        raise WireError("invalid_worker")
    return dict(status=outcome["status"], request_id=_identity(outcome["request_id"]),
        attempt_id=_identity(outcome["attempt_id"]), trace=_trace(outcome["trace"], encode),
        value=value, error=error, worker={key: _identity(item) for key, item in worker.items()})


def encode_outcome(outcome):
    return _outcome(outcome, True)


def decode_outcome(outcome):
    return _outcome(outcome, False)
