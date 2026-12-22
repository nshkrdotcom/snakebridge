"""Reviewed single-argument Python exports for the linked serial profile."""

import hashlib
import importlib
import json
import sys
import secrets
from pathlib import Path
from snakepit_guest.driver import serve


def load(v):
    t = v["type"]
    if t == "integer":
        return int(v["value"])
    if t == "list":
        return [load(x) for x in v["value"]]
    if t in ("string", "float", "bytes", "boolean"):
        return v["value"]
    raise ValueError("unsupported input")


def dump(v):
    if type(v) is list:
        return dict(type="list", value=[dump(x) for x in v])
    if type(v) is int:
        return dict(type="integer", value=str(v))
    return dict(
        type={str: "string", float: "float", bytes: "bytes", bool: "boolean"}[type(v)],
        value=v,
    )


class Handler:
    def __init__(self, path, deployment):
        self.deployment = deployment
        data = Path(path).read_bytes()
        self.digest = hashlib.sha256(data).hexdigest()
        self.exports = {}
        self.scope = None
        self.objects = {}
        for row in json.loads(data):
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
            arg = self.buffer(payload["value"])
        else:
            arg = load(payload)
        if row["output"] == "handle" and (
            scope is None or self.scope != scope or len(self.objects) >= 32
        ):
            raise ValueError("invalid scope")
        return (row, func), arg, scope

    def invoke(self, prepared, budget_ms):
        binding, arg, scope = prepared
        if binding is None:
            if arg["name"] == "open_scope" and self.scope is None:
                return arg["payload"], None, ("open", scope)
            if self.scope is None or scope != self.scope:
                raise ValueError("invalid scope")
            if arg["name"] == "release":
                handle = arg["payload"]["value"][0]["value"]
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
        return dump(result), None, None

    def commit(self, staged):
        if staged[2] is None:
            return
        action, arg = staged[2]
        if action == "open":
            self.scope = {
                k: load(v) if v["type"] != "null" else None
                for k, v in staged[0]["value"]
            }
        elif action == "put":
            self.objects[arg[0]["id"]] = arg
        elif action == "release":
            self.objects.pop(arg)
        elif action == "close":
            self.close_all()

    def abort(self, staged):
        if staged[2] and staged[2][0] == "put":
            del staged[2][1][1][:]

    def close_all(self):
        self.objects.clear()
        self.scope = None


if __name__ == "__main__":
    serve(lambda: Handler(sys.argv[1], sys.argv[2]))
