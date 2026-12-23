"""Reviewed single-argument Python exports for the linked serial profile."""

import hashlib
import importlib
import json
import math
import sys
import secrets
from pathlib import Path
from snakepit_guest.driver import serve


def check(kind, value):
    if kind == "list":
        if type(value) is not list:
            raise ValueError("list")
        for item in value:
            check("i64", item)
    elif kind == "i64":
        if type(value) is not int or not -(2**63) <= value < 2**63:
            raise ValueError("integer range")
    elif kind == "float":
        if type(value) is not float or not math.isfinite(value):
            raise ValueError("finite float required")
    elif type(value) is not {"boolean": bool, "bytes": bytes, "string": str}.get(kind):
        raise ValueError("wrong value type")
    return value


def load(v, kind=None):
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
        data = Path(path).read_bytes()
        self.digest = hashlib.sha256(data).hexdigest()
        self.exports = {}
        self.scope = None
        self.objects = {}
        rows = json.loads(data)
        if type(rows) is not list or not rows:
            raise ValueError("expected nonempty exports")
        for row in rows:
            if self.exports and row["name"] <= next(reversed(self.exports)):
                raise ValueError("exports must be strictly ordered")
            module = importlib.import_module(row["library"])
            source = getattr(module, "__file__", None) or sys.executable
            if (
                hashlib.sha256(Path(source).read_bytes()).hexdigest()
                != row["source_sha256"]
            ):
                raise ValueError("changed library")
            func = getattr(module, row["symbol"])
            self.exports[row["name"]] = (row, func)

    def describe(self):
        return self.digest, self.deployment

    def buffer(self, handle):
        expected, obj = self.objects[handle["id"]]
        if handle != expected:
            raise ValueError("invalid handle")
        return obj

    def prepare(self, op, scope):
        if op["namespace"] == "snakepit.resource":
            return None, op, scope
        row, func = self.exports[op["name"]]
        if op["namespace"] != "python" or op["ref"] != row["ref"]:
            raise ValueError("unapproved export")
        payload = op["payload"]
        if row["input"] == "handle":
            if scope is None or scope != self.scope:
                raise ValueError("invalid scope")
            if set(payload) != {"type", "value"} or payload["type"] != "handle":
                raise ValueError("handle required")
            arg = self.buffer(payload["value"])
        else:
            arg = load(payload, row["input"])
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
                match arg["payload"]:
                    case {"type": "list", "value": [{"type": "handle", "value": handle} as item]} as payload if len(item) == len(payload) == 2:
                        pass
                    case _:
                        raise ValueError("release requires one handle")
                self.buffer(handle)
                key = handle["id"]
                return dict(type="null"), None, ("release", key)
            if arg["name"] == "close_scope":
                return dict(type="null"), None, ("close", None)
            raise ValueError("unknown control")
        row, func = binding
        try:
            result = func(arg)
        except Exception:
            return (
                dict(type="null"),
                dict(
                    code="foreign_error",
                    message="Python call failed",
                    details=dict(type="map", value=[]),
                ),
                None,
            )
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
        return dump(result, row["output"]), None, None

    def commit(self, staged):
        if staged[2] is None:
            return
        action, arg = staged[2]
        if action == "open":
            self.scope = arg
        elif action == "put":
            self.objects[arg[0]["id"]] = arg
        elif action == "release":
            self.objects.pop(arg)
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
