"""Trusted Python semantics inside one serial guest incarnation.

The host admits already-authorized scopes, fences the exact route and quiesces
in-flight operations before closing a scope. The adapter owns only strong
references to objects it returned. The serial lock is an explicit execution
policy, not a cancellation mechanism. A blocked guest retains its physical
slot until completion or verified retirement. No production endpoint is
registered by importing this module.
"""
from collections.abc import Iterator
from dataclasses import dataclass, field
from importlib import import_module
import math
import threading
from uuid import uuid4

from snakepit_guest import Extension, Handle, Route, validate


class GuestError(ValueError):
    """An adapter input, resource or unsupported-operation failure."""


@dataclass
class _Traversal:
    remaining: int = 1024
    pending: dict = field(default_factory=dict)
    aliases: dict = field(default_factory=dict)
    active: set = field(default_factory=set)

    def visit(self, depth):
        self.remaining -= 1
        if depth > 32 or self.remaining < 0:
            raise GuestError("value_limit")


class Guest:
    def __init__(self, route, capacity=1024):
        if not isinstance(route, Route):
            raise TypeError("route must be a snakepit_guest.Route")
        if type(capacity) is not int or capacity < 1:
            raise ValueError("capacity must be positive")
        self.route = route
        self.capacity = capacity
        self._objects = {}
        self._serial = threading.RLock()

    def count(self, scope):
        with self._serial:
            return sum(owner == scope for owner, _ in self._objects)

    def encode(self, scope, value):
        """Convert to the canonical value algebra and publish provisional handles together."""
        with self._serial:
            tx = _Traversal()
            result = self._encode(scope, value, tx, 0)
            # Before committing guest resources, check the same canonical limits
            # and scalar grammar the wire binding will enforce on this result.
            validate(result)
            self._objects.update(tx.pending)
            return result

    def _reference(self, scope, obj, tx):
        if not isinstance(scope, str) or not scope:
            raise GuestError("scope_required")
        alias = tx.aliases.get(id(obj))
        if alias is not None:
            return alias
        kind = "iterator" if isinstance(obj, Iterator) else "object"
        if kind == "iterator":
            # A cursor is linear. A second owner could finalize another
            # scope's live iterator. The table is bounded by worker capacity.
            for (owner, token), (stored_kind, stored) in self._objects.items():
                if stored_kind == kind and stored is obj:
                    if owner != scope:
                        raise GuestError("cursor_owned")
                    handle = Handle(self.route, scope, token, kind)
                    tx.aliases[id(obj)] = handle
                    return handle
        if len(self._objects) + len(tx.pending) >= self.capacity:
            raise GuestError("resource_limit")
        token = uuid4().hex
        handle = Handle(self.route, scope, token, kind)
        tx.pending[(scope, token)] = (handle.kind, obj)
        # id(obj) is only a transient identity key while strong refs are held.
        tx.aliases[id(obj)] = handle
        return handle

    def _encode(self, scope, value, tx, depth):
        tx.visit(depth)
        if value is None or type(value) in (bool, int, str, bytes):
            return value
        if type(value) is float:
            if math.isfinite(value):
                return value
            return Extension("python.float", 1, "nan" if math.isnan(value) else
                             ("infinity" if value > 0 else "-infinity"))
        if type(value) not in (list, dict, tuple, set, frozenset):
            return self._reference(scope, value, tx)
        if len(value) > tx.remaining:
            raise GuestError("value_limit")
        if id(value) in tx.active:
            raise GuestError("cyclic_value")
        tx.active.add(id(value))
        try:
            def encode_child(child):
                return self._encode(scope, child, tx, depth + 1)
            if type(value) is dict:
                if all(type(k) is str for k in value):
                    return {k: encode_child(v) for k, v in value.items()}
                return Extension("python.dict", 1,
                                 [[encode_child(k), encode_child(v)] for k, v in value.items()])
            items = [encode_child(item) for item in value]
            if type(value) is list:
                return items
            return Extension("python." + type(value).__name__, 1, items)
        finally:
            tx.active.remove(id(value))

    def _entry(self, scope, handle):
        if not isinstance(handle, Handle) or handle.route != self.route or handle.scope_id != scope:
            raise GuestError("scope_mismatch")
        entry = self._objects.get((scope, handle.id))
        if entry is None:
            raise GuestError("absent")
        if handle.kind != entry[0]:
            raise GuestError("resource_kind")
        return entry[1]

    def decode(self, scope, value):
        """Canonical values arrive after Snakepit wire validation."""
        with self._serial:
            validate(value)
            self._preflight(scope, value)
            return self._decode(scope, value, _Traversal(), 0)

    def _preflight(self, scope, value):
        pending = [value]
        while pending:
            node = pending.pop()
            if type(node) is Handle:
                self._entry(scope, node)
            elif type(node) is Extension:
                pending.append(node.value)
            elif type(node) is list:
                pending.extend(node)
            elif type(node) is dict:
                pending.extend(node.values())

    def _decode(self, scope, value, tx, depth):
        tx.visit(depth)
        def child(v):
            return self._decode(scope, v, tx, depth + 1)
        if isinstance(value, Handle):
            return self._entry(scope, value)
        if isinstance(value, Extension):
            if value.version != 1:
                raise GuestError("unsupported_extension")
            if value.namespace == "python.float":
                allowed = {"nan": math.nan, "infinity": math.inf, "-infinity": -math.inf}
                if not isinstance(value.value, str) or value.value not in allowed:
                    raise GuestError("invalid_float")
                return allowed[value.value]
            if not isinstance(value.value, list):
                raise GuestError("invalid_container")
            if value.namespace == "python.dict":
                output = {}
                for pair in value.value:
                    if not isinstance(pair, list) or len(pair) != 2:
                        raise GuestError("invalid_pair")
                    key, item = child(pair[0]), child(pair[1])
                    if key in output:
                        raise GuestError("duplicate_key")
                    output[key] = item
                return output
            types = {"python.tuple": tuple, "python.set": set, "python.frozenset": frozenset}
            if value.namespace not in types:
                raise GuestError("unsupported_extension")
            return types[value.namespace](child(item) for item in value.value)
        if isinstance(value, list):
            return [child(item) for item in value]
        if isinstance(value, dict) and all(type(k) is str for k in value):
            return {k: child(v) for k, v in value.items()}
        if value is None or type(value) in (bool, int, str, bytes) or (
                type(value) is float and math.isfinite(value)):
            return value
        raise GuestError("unsupported_value")

    def release(self, scope, handle):
        with self._serial:
            try:
                obj = self._entry(scope, handle)
            except GuestError as error:
                if error.args == ("absent",):
                    return "absent"
                raise
            if handle.kind == "iterator":
                finalizer = getattr(obj, "close", None)
                if finalizer is not None:
                    finalizer()  # Exception retains obligation for retry/retirement.
            del self._objects[scope, handle.id]
            return "released"

    def close_scope(self, scope):
        with self._serial:
            matches = [(key, entry[0]) for key, entry in self._objects.items() if key[0] == scope]
            for (_, token), kind in matches:
                self.release(scope, Handle(self.route, scope, token, kind))
            return len(matches)

    def next(self, scope, handle):
        receipt = self._next_receipt(scope, handle)
        return receipt["state"], receipt["value"]

    def _next_receipt(self, scope, handle):
        with self._serial:
            iterator = self._entry(scope, handle)
            if handle.kind != "iterator":
                raise GuestError("resource_kind")
            try:
                value = next(iterator)
                # Stage all new handles against the actual reply, including
                # cursor framing. The framing consumes the same value budget.
                return self.encode(scope, {"state": "item", "value": value})
            except StopIteration:
                self.release(scope, handle)
                return {"state": "done", "value": None}
            except Exception:
                self.release(scope, handle)
                raise

    def invoke(self, scope, opcode, payload):
        """Execute one lowered Python v1 operation selected by an enclosing profile."""
        with self._serial:
            if not isinstance(payload, dict) or set(payload) != {"target", "args", "kwargs"}:
                raise GuestError("invalid_payload")
            validate(payload)
            target, args, kwargs = payload["target"], payload["args"], payload["kwargs"]
            if not isinstance(args, list) or not isinstance(kwargs, dict) or not all(
                    isinstance(k, str) for k in kwargs):
                raise GuestError("invalid_arguments")
            if opcode in {"release", "next", "close_cursor"}:
                if args or kwargs:
                    raise GuestError("unexpected_arguments")
                if opcode == "next":
                    return self._next_receipt(scope, target)
                if opcode == "close_cursor" and (not isinstance(target, Handle) or target.kind != "iterator"):
                    raise GuestError("resource_kind")
                return self.release(scope, target)
            # Materializing containers may execute __hash__ or __eq__. Validate
            # all identities under the same serial lock before constructing any.
            # Explicit release above permits absence on the exact route.
            self._preflight(scope, payload)
            if not isinstance(target, list) or len(target) != 2 or not isinstance(target[1], str):
                raise GuestError("invalid_target")
            owner, name = target
            if opcode in {"get", "attr"} and (args or kwargs):
                raise GuestError("unexpected_arguments")
            if opcode == "set_attr" and (len(args) != 1 or kwargs):
                raise GuestError("unexpected_arguments")
            # Import and descriptor lookup may execute Python. Resolve nested
            # argument handles and extension semantics before either operation.
            decoded_args, decoded_kwargs = self._decode(scope, [args, kwargs], _Traversal(), 0)
            if opcode in {"call", "get", "construct"} and isinstance(owner, str):
                subject = import_module(owner)
            elif opcode in {"method", "attr", "set_attr"} and isinstance(owner, Handle):
                subject = self._entry(scope, owner)
            else:
                raise GuestError("unsupported_operation")
            if opcode == "set_attr":
                setattr(subject, name, decoded_args[0])
                return None
            member = getattr(subject, name)
            if opcode in {"get", "attr"}:
                return self.encode(scope, member)
            return self.encode(scope, member(*decoded_args, **decoded_kwargs))
