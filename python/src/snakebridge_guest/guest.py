"""Serial Python semantics and resource authority for one guest incarnation.

The channel authenticates a client session and supplies scope identity from the
host authority. This adapter fences it again at the actual Python object table.
It never kills processes, retries calls, reconnects, schedules a pool, or claims
that cancellation stopped arbitrary Python. The serial lock is enforced here
so other clients cannot bypass an Elixir endpoint's concurrency assumptions.
"""
from collections.abc import AsyncIterable, Iterator
from concurrent.futures import Future
from contextvars import ContextVar
from copy import deepcopy
from dataclasses import dataclass, field
from importlib import import_module
import inspect
import math
import threading
from uuid import uuid4

from .router import GuestRouter
from .values import Bytes, Extension, Handle, GuestError, identifier, validate

def finalize_resource(obj, name, *, optional=False):
    """Attempt one cleanup. The owning table decides how to retain failed debt."""
    try:
        method = getattr(obj, name, None) if optional else getattr(obj, name)
        if not optional or method is not None:
            method()
        return True
    except BaseException:
        return False


_TRACE = ContextVar("snakebridge_trace", default=None)
_SCOPE_FIELDS = ("authority_id", "authority_epoch", "domain_id", "domain_epoch",
                 "id", "owner_id", "generation", "pool")


def current_trace():
    """Return the current invocation's causal context; it grants no authority."""
    value = _TRACE.get()
    if value is None:
        return None
    return deepcopy(value)


@dataclass
class _Transaction:
    pending: dict = field(default_factory=dict)
    aliases: dict = field(default_factory=dict)
    active: set = field(default_factory=set)
    remaining: int = 10_000
    policy: str = "copy"
    advanced: Handle | None = None

    def visit(self, depth):
        self.remaining -= 1
        if depth > 32 or self.remaining < 0:
            raise GuestError("value_limit")


class Guest:
    capabilities = {
        "language": "python", "semantics": "snakebridge.python/2", "serial": True,
        "scopes": True, "handles": True, "pull_iterators": True,
        "callbacks": False, "push_streams": False, "durable_jobs": False,
        "replay": False, "resume": False,
    }

    def __init__(self, worker_id, incarnation_id, *, capacity=1024, scope_capacity=4096,
                 trust_profile="contract_bound", adapters=(), environment_claims=None, export_table=None):
        if not identifier(worker_id) or not identifier(incarnation_id):
            raise GuestError("invalid_worker_identity")
        if type(capacity) is not int or capacity < 1 or type(scope_capacity) is not int or scope_capacity < 1:
            raise GuestError("invalid_capacity")
        self.worker_id = worker_id
        self.incarnation_id = incarnation_id
        self.capacity = capacity
        self.scope_capacity = scope_capacity
        self._scopes = {}
        self._objects = {}
        self._serial = threading.RLock()
        self._router = GuestRouter(trust_profile, adapters)
        self._revoked = set()
        # The host authenticates the table with its release. This is an extra
        # restriction on trusted FFI. It never enables reflective dispatch.
        self._exports = None
        if trust_profile == "contract_bound" and export_table is None:
            raise GuestError("invalid_export_table")
        if export_table is not None:
            if (trust_profile != "contract_bound" or type(export_table) is not dict or export_table.get("schema") != "snakebridge.python.exports/2"
                    or not identifier(export_table.get("generation_id")) or not export_table.get("exports")):
                raise GuestError("invalid_export_table")
            entries = export_table["exports"]
            if type(entries) is not list or len(entries) > 4096:
                raise GuestError("invalid_export_table")
            routes = {}
            for e in entries:
                if (type(e) is not dict or type(e.get("receiver")) is not bool
                        or not all(identifier(e.get(k)) for k in ("operation_id", "interface_id", "binding_id", "kind"))
                        or (not e["receiver"] and not identifier(e.get("module"), 1024))
                        or (e["receiver"] and e.get("module") is not None and not identifier(e.get("module"), 1024))
                        or type(e.get("path")) is not list
                        or not 1 <= len(e["path"]) <= 32 or not all(identifier(p, 1024) for p in e["path"])):
                    raise GuestError("invalid_export_table")
                pair = (e["operation_id"], e["interface_id"])
                if pair in routes:
                    raise GuestError("ambiguous_export")
                routes[pair] = (e["kind"], None if e["receiver"] else e["module"], tuple(e["path"]))
            self._exports = frozenset(pair + route for pair, route in routes.items())
        self.cleanup_failed = False
        # Advertised namespaces describe support only.
        reflective = trust_profile in ("contract_bound", "trusted_dynamic")
        self.capabilities = dict(type(self).capabilities) if reflective else {"serial": True}
        self.capabilities.update({
            "capability_schema": "snakepit.capabilities/1",
            "operations": {ns: True for ns in self._router.namespaces},
            "guarantees": {"serial_execution": True, "resource_scopes": reflective},
            "extensions": {"snakebridge.python/2": {
                "awaitables": "refuse", "result_policies": ["copy", "strict_copy", "ref"],
                "pull_iterators": True}} if reflective else {},
            "trust_profile": trust_profile, "claims": environment_claims or {},
        })
        if reflective:
            self.capabilities["operations"]["snakepit.resource"] = True
        validate(self.capabilities)

    @property
    def resource_count(self):
        with self._serial:
            return len(self._objects)

    def _scope_key(self, scope):
        self._validate_scope(scope)
        return scope["authority_id"], scope["authority_epoch"], scope["id"]

    def _validate_scope(self, scope):
        if type(scope) is not dict or set(scope) != set(_SCOPE_FIELDS):
            raise GuestError("invalid_scope")
        if not all(identifier(scope[name]) for name in _SCOPE_FIELDS if name not in ("generation", "pool")):
            raise GuestError("invalid_scope")
        if type(scope["generation"]) is not int or not 0 <= scope["generation"] <= 2**32 - 1:
            raise GuestError("invalid_scope")
        if scope["pool"] is not None and type(scope["pool"]) is not dict:
            raise GuestError("invalid_scope")
        validate(scope["pool"], max_depth=4, max_items=64, max_bytes=4096)
        if scope["domain_id"] != self.worker_id or scope["domain_epoch"] != self.incarnation_id:
            raise GuestError("stale_scope")

    def _scope(self, scope):
        if scope is None:
            return None
        key = self._scope_key(scope)
        known = self._scopes.get(key)
        if known is None or any(known[name] != scope[name] for name in _SCOPE_FIELDS):
            raise GuestError("stale_scope")
        return key

    def open_scope(self, scope):
        with self._serial:
            key = self._scope_key(scope)
            known = self._scopes.get(key)
            if known is not None:
                if any(known[name] != scope[name] for name in _SCOPE_FIELDS):
                    raise GuestError("scope_conflict")
                return None
            if len(self._scopes) >= self.scope_capacity:
                raise GuestError("scope_limit")
            self._scopes[key] = dict(scope)
            return None

    def close_scope(self, scope):
        with self._serial:
            key = self._scope_key(scope)
            if key not in self._scopes:
                return None
            self._scope(scope)
            failed = False
            for object_key, (kind, _obj) in list(self._objects.items()):
                if object_key[:3] == key:
                    try:
                        self.release(scope, self._handle(scope, object_key[3], kind))
                    except BaseException:
                        failed = True
            if failed:
                raise GuestError("cleanup_unresolved")
            del self._scopes[key]
            return None

    def close_all(self):
        """End one authenticated client session after its execution is quiescent.

        A finalizer failure propagates and retains unfinished obligations. The
        channel must quarantine that session, not admit a replacement owner.
        """
        with self._serial:
            for scope in list(self._scopes.values()):
                try:
                    self.close_scope(scope)
                except BaseException:
                    self.cleanup_failed = True
            if self.cleanup_failed:
                raise GuestError("cleanup_unresolved")
            return None

    def _handle(self, scope, resource_id, kind):
        return Handle(scope["authority_id"], scope["authority_epoch"], self.worker_id,
                      self.incarnation_id, scope["id"], scope["generation"],
                      scope["owner_id"], resource_id, kind)

    def _entry(self, scope, handle):
        key = self._scope(scope)
        if key is None or type(handle) is not Handle:
            raise GuestError("scope_required")
        expected = self._handle(scope, handle.id, handle.kind)
        if handle != expected:
            raise GuestError("stale_handle")
        object_key = (*key, handle.id)
        if object_key in self._revoked:
            raise GuestError("stale_handle")
        entry = self._objects.get(object_key)
        if entry is None or entry[0] != handle.kind:
            raise GuestError("stale_handle")
        return entry[1]

    def _preflight(self, scope, value, *, managed_cursor=False):
        validate(value)
        self._scope(scope)
        pending = [value]
        while pending:
            node = pending.pop()
            if type(node) is Handle:
                self._entry(scope, node)
                if node.kind == "iterator" and not managed_cursor:
                    raise GuestError("managed_cursor_requires_cursor_operation")
            elif type(node) is Extension:
                pending.append(node.value)
            elif type(node) is list:
                pending.extend(node)
            elif type(node) is dict:
                pending.extend(node.values())

    def encode(self, scope, value):
        with self._serial:
            self._scope(scope)
            transaction = _Transaction()
            output = self._encode(scope, value, transaction, 0)
            validate(output)
            self._objects.update(transaction.pending)
            return output

    @staticmethod
    def _reject_activity(value):
        # Inspect only exact builtin containers; never traverse arbitrary user
        # attributes or cancel activity owned by an unknown caller.
        seen, pending, remaining = set(), [(value, 0)], 10_000
        while pending:
            node, depth = pending.pop()
            remaining -= 1
            if depth > 32 or remaining < 0:
                raise GuestError("value_limit")
            if inspect.isawaitable(node) or isinstance(node, (AsyncIterable, Future)):
                raise GuestError("unsupported_awaitable")
            if type(node) in (dict, list, tuple, set, frozenset) and id(node) not in seen:
                seen.add(id(node))
                count = len(node) * (2 if type(node) is dict else 1)
                if count > remaining - len(pending):
                    raise GuestError("value_limit")
                if type(node) is dict:
                    for key, child in node.items():
                        pending.extend(((key, depth + 1), (child, depth + 1)))
                else:
                    pending.extend((child, depth + 1) for child in node)

    def _reference(self, scope, value, transaction):
        self._reject_activity(value)
        if transaction.policy == "strict_copy":
            raise GuestError("non_copyable_value")
        key = self._scope(scope)
        if key is None:
            raise GuestError("scope_required")
        known = transaction.aliases.get(id(value))
        if known is not None:
            return known
        kind = "iterator" if isinstance(value, Iterator) else "object"
        if kind == "iterator":
            for stored_key, (stored_kind, stored_value) in self._objects.items():
                if stored_kind == "iterator" and stored_value is value:
                    if stored_key in self._revoked:
                        raise GuestError("stale_handle")
                    if stored_key[:3] != key:
                        raise GuestError("cursor_owned")
                    handle = self._handle(scope, stored_key[3], kind)
                    transaction.aliases[id(value)] = handle
                    return handle
        if len(self._objects) + len(transaction.pending) >= self.capacity:
            raise GuestError("resource_limit")
        token = uuid4().hex
        handle = self._handle(scope, token, kind)
        transaction.pending[(*key, token)] = (kind, value)
        transaction.aliases[id(value)] = handle
        return handle

    def _encode(self, scope, value, transaction, depth):
        transaction.visit(depth)
        if inspect.isawaitable(value) or isinstance(value, (AsyncIterable, Future)):
            raise GuestError("unsupported_awaitable")
        if value is None or type(value) in (bool, int, str):
            return value
        if type(value) is bytes:
            return Bytes(value)
        if type(value) is float:
            if math.isfinite(value):
                return value
            name = "nan" if math.isnan(value) else ("infinity" if value > 0 else "negative_infinity")
            return Extension("python", "float", name)
        if type(value) not in (dict, list, tuple, set, frozenset):
            return self._reference(scope, value, transaction)
        if len(value) > transaction.remaining:
            raise GuestError("value_limit")
        if id(value) in transaction.active:
            raise GuestError("cyclic_value")
        transaction.active.add(id(value))
        try:
            def child(item):
                return self._encode(scope, item, transaction, depth + 1)
            if type(value) is dict:
                return Extension("python", "dict", [[child(key), child(item)] for key, item in value.items()])
            items = [child(item) for item in value]
            if type(value) is list:
                return items
            return Extension("python", type(value).__name__, items)
        finally:
            transaction.active.remove(id(value))

    def decode(self, scope, value):
        with self._serial:
            self._preflight(scope, value)
            return self._decode(scope, value)

    def _decode(self, scope, value):
        if type(value) is Handle:
            return self._entry(scope, value)
        if type(value) is Bytes:
            return value.data
        if type(value) is Extension:
            if value.namespace != "python":
                raise GuestError("unsupported_extension")
            if value.name == "float":
                allowed = {"nan": math.nan, "infinity": math.inf, "negative_infinity": -math.inf}
                if type(value.value) is not str or value.value not in allowed:
                    raise GuestError("invalid_float")
                return allowed[value.value]
            if type(value.value) is not list:
                raise GuestError("invalid_container")
            if value.name == "dict":
                output = {}
                for pair in value.value:
                    if type(pair) is not list or len(pair) != 2:
                        raise GuestError("invalid_pair")
                    key, item = self._decode(scope, pair[0]), self._decode(scope, pair[1])
                    if key in output:
                        raise GuestError("duplicate_key")
                    output[key] = item
                return output
            container = {"tuple": tuple, "set": set, "frozenset": frozenset}.get(value.name)
            if container is None:
                raise GuestError("unsupported_extension")
            return container(self._decode(scope, item) for item in value.value)
        if type(value) is list:
            return [self._decode(scope, item) for item in value]
        if type(value) is dict:
            return {key: self._decode(scope, item) for key, item in value.items()}
        return value

    def release(self, scope, handle):
        with self._serial:
            key = self._scope(scope)
            if type(handle) is not Handle or handle != self._handle(scope, handle.id, handle.kind):
                raise GuestError("stale_handle")
            object_key = (*key, handle.id)
            entry = self._objects.get(object_key)
            if entry is None:
                return None
            if entry[0] != handle.kind:
                raise GuestError("stale_handle")
            if object_key in self._revoked:
                raise GuestError("cleanup_unresolved")
            self._revoked.add(object_key)
            if handle.kind == "iterator" and not finalize_resource(entry[1], "close", optional=True):
                self.cleanup_failed = True
                raise GuestError("cleanup_unresolved")
            del self._objects[object_key]
            self._revoked.discard(object_key)
            return None

    def next(self, scope, handle):
        operation = {"namespace": "snakebridge.python/2", "name": "next",
                     "payload": {"receiver": handle, "args": [], "kwargs": {}}}
        return self.invoke(scope, operation)

    def _invalidate_advanced(self, scope, transaction):
        handle = transaction.advanced
        if handle is None:
            return None
        try:
            self.release(scope, handle)
            return "completed"
        except Exception:
            # Retain the inaccessible object solely for session cleanup.
            self.cleanup_failed = True
            return "failed"

    @staticmethod
    def _policy(payload):
        policy = payload.get("result_policy", {"mode": "copy"})
        if type(policy) is not dict or set(policy) != {"mode"} or policy["mode"] not in ("copy", "strict_copy", "ref"):
            raise GuestError("invalid_result_policy")
        return policy["mode"]

    def _prepare(self, scope, operation):
        if type(operation) is not dict:
            raise GuestError("unsupported_operation")
        namespace = operation.get("namespace")
        adapter = self._router.authorize(namespace)
        if adapter is not None:
            if operation.get("ref") is not None:
                raise GuestError("contract_adapter_profile_deferred")
            # Named operations are copied-value-only in the initial profile.
            if scope is not None:
                raise GuestError("scope_unsupported")
            self._preflight(None, operation.get("payload"))
            return adapter.prepare(operation.get("name"), operation.get("payload"))
        name, payload = operation.get("name"), operation.get("payload")
        if type(payload) is not dict:
            raise GuestError("invalid_payload")
        self._policy(payload)
        contract = operation.get("ref")
        if contract is not None:
            if (type(contract) is not dict or set(contract) != {"operation_id", "interface_id"}
                    or not identifier(contract.get("operation_id")) or not identifier(contract.get("interface_id"))):
                raise GuestError("invalid_contract")
        keys = set(payload) - {"result_policy"}
        args, kwargs = payload.get("args"), payload.get("kwargs")
        if type(args) is not list:
            raise GuestError("invalid_arguments")
        pairs = self._keyword_pairs(kwargs)
        if name in ("next", "close_cursor", "materialize"):
            if contract is not None:
                raise GuestError("unapproved_export")
            if keys != {"receiver", "args", "kwargs"} or args or pairs:
                raise GuestError("invalid_cursor_operation")
            handle = payload["receiver"]
            if type(handle) is not Handle or (name != "materialize" and handle.kind != "iterator"):
                raise GuestError("invalid_cursor")
        else:
            if name in ("call", "construct", "class_method", "static_method", "get"):
                expected = {"module", "path", "args", "kwargs"}
                if not identifier(payload.get("module"), 1024):
                    raise GuestError("invalid_module")
            elif name in ("method", "attr", "set_attr"):
                expected = {"receiver", "path", "args", "kwargs"}
                if type(payload.get("receiver")) is not Handle:
                    raise GuestError("invalid_receiver")
            else:
                raise GuestError("unsupported_operation")
            if keys != expected:
                raise GuestError("invalid_payload")
            path = payload.get("path")
            if type(path) is not list or not 1 <= len(path) <= 32 or not all(identifier(p, 1024) for p in path):
                raise GuestError("invalid_path")
            if self._exports is not None or contract is not None:
                if (self._exports is None or contract is None or
                        (contract["operation_id"], contract["interface_id"], name,
                         payload.get("module"), tuple(path)) not in self._exports):
                    raise GuestError("unapproved_export")
            if name in ("get", "attr") and (args or pairs):
                raise GuestError("unexpected_arguments")
            if name == "set_attr" and (len(args) != 1 or pairs):
                raise GuestError("unexpected_arguments")
        if name == "materialize" and payload["receiver"].kind == "iterator":
            raise GuestError("managed_cursor_requires_cursor_operation")
        self._preflight(scope, payload, managed_cursor=name in ("next", "close_cursor"))

    @staticmethod
    def _keyword_pairs(kwargs):
        if type(kwargs) is dict:
            return list(kwargs.items())
        if type(kwargs) is not Extension or (kwargs.namespace, kwargs.name) != ("python", "dict") or type(kwargs.value) is not list:
            raise GuestError("invalid_arguments")
        seen = set()
        for pair in kwargs.value:
            if type(pair) is not list or len(pair) != 2 or type(pair[0]) is not str or pair[0] in seen:
                raise GuestError("invalid_keyword")
            seen.add(pair[0])
        return kwargs.value

    def _dispatch(self, scope, operation, transaction, prepared=None):
        name, payload = operation["name"], operation["payload"]
        adapter = self._router.authorize(operation["namespace"])
        if adapter is not None:
            transaction.policy = "strict_copy"
            result = adapter.invoke(prepared)
            return self._encode_result(None, result, transaction)
        transaction.policy = self._policy(payload)
        if name == "materialize":
            if transaction.policy == "ref":
                raise GuestError("invalid_result_policy")
            return self._encode_result(scope, self._entry(scope, payload["receiver"]), transaction)
        if name == "close_cursor":
            return self.release(scope, payload["receiver"])
        if name == "next":
            handle = payload["receiver"]
            try:
                raw = next(self._entry(scope, handle))
            except StopIteration:
                self.release(scope, handle)
                return {"state": "done", "value": None}
            except BaseException:
                try:
                    self.release(scope, handle)
                except BaseException:
                    pass  # Preserve the primary error; cleanup_failed is monotonic.
                raise
            transaction.advanced = handle
            return {"state": "item", "value": self._encode_result(scope, raw, transaction)}
        # Decode only after every nested handle is checked. Building a dict/set
        # may call arbitrary user __hash__ or __eq__ methods.
        args = self._decode(scope, payload["args"])
        kwargs = {key: self._decode(scope, item) for key, item in self._keyword_pairs(payload["kwargs"])}
        subject = (self._entry(scope, payload["receiver"]) if "receiver" in payload
                   else import_module(payload["module"]))
        for segment in payload["path"][:-1]:
            subject = getattr(subject, segment)
        member = payload["path"][-1]
        if name == "set_attr":
            setattr(subject, member, args[0])
            return None
        value = getattr(subject, member)
        owned_coroutine = False
        if name not in ("get", "attr"):
            owned_coroutine = inspect.iscoroutinefunction(value)
            value = value(*args, **kwargs)
        return self._encode_result(scope, value, transaction, owned_coroutine=owned_coroutine)

    def _encode_result(self, scope, value, transaction, *, owned_coroutine=False):
        if inspect.isawaitable(value):
            # Never cancel a foreign Task/Future. A never-started native coroutine
            # produced by this call can be closed without running its body.
            if owned_coroutine and inspect.iscoroutine(value) and inspect.getcoroutinestate(value) == inspect.CORO_CREATED:
                value.close()
            raise GuestError("unsupported_awaitable")
        if transaction.policy == "ref":
            return self._reference(scope, value, transaction)
        return self._encode(scope, value, transaction, 0)

    def invoke(self, scope, operation):
        """In-process semantic entry point; transports use execute for outcomes."""
        with self._serial:
            prepared = self._prepare(scope, operation)
            transaction = _Transaction()
            try:
                result = self._dispatch(scope, operation, transaction, prepared)
                validate(result)
                self._objects.update(transaction.pending)
                return result
            except Exception:
                if transaction.advanced is not None:
                    self._invalidate_advanced(scope, transaction)
                    raise GuestError("cursor_item_encoding_failed") from None
                raise

    def _resource(self, operation):
        payload, name = operation.get("payload"), operation.get("name")
        if type(payload) is not dict or type(payload.get("scope")) is not dict:
            raise GuestError("invalid_resource_operation")
        scope = payload["scope"]
        if name == "open_scope" and set(payload) == {"scope"}:
            return self.open_scope(scope)
        if name == "close_scope" and set(payload) in ({"scope"}, {"scope", "reason"}):
            if "reason" in payload and not identifier(payload["reason"]):
                raise GuestError("invalid_resource_operation")
            return self.close_scope(scope)
        if name == "release" and set(payload) == {"scope", "handles"} and type(payload["handles"]) is list:
            if len(payload["handles"]) > 32:
                raise GuestError("handle_limit")
            self._scope(scope)
            handles, seen = [], set()
            for raw in payload["handles"]:
                try:
                    handle = raw if type(raw) is Handle else Handle(**raw)
                except (TypeError, ValueError):
                    raise GuestError("invalid_handle") from None
                validate(handle)
                if handle != self._handle(scope, handle.id, handle.kind):
                    raise GuestError("stale_handle")
                if handle.id in seen:
                    raise GuestError("duplicate_handle")
                self._entry(scope, handle)
                seen.add(handle.id)
                handles.append(handle)
            failed = False
            for handle in handles:
                try:
                    self.release(scope, handle)
                except BaseException:
                    failed = True
            if failed:
                raise GuestError("cleanup_unresolved")
            return None
        raise GuestError("unsupported_operation")

    def execute(self, request, finalize=None):
        """Settle a decoded request once and publish new handles transactionally.

        ``finalize(outcome)`` must encode and bound the complete response frame.
        It is called before pending resource handles commit. It must not send:
        sending occurs after this method returns, so a send failure cannot be
        mistaken for evidence that the peer never received a response.
        """
        with self._serial:
            outcome = {"status": "rejected", "request_id": request.get("request_id"),
                       "attempt_id": request.get("attempt_id"), "trace": request.get("trace"),
                       "value": None, "error": None,
                       "worker": {"worker_id": self.worker_id, "incarnation_id": self.incarnation_id}}
            transaction = _Transaction()
            token = _TRACE.set(request.get("trace"))
            started = False
            encoding = False
            try:
                if not identifier(request.get("request_id")) or not identifier(request.get("attempt_id")):
                    raise GuestError("invalid_request")
                if type(request.get("budget_ms")) is not int or not 0 < request["budget_ms"] <= 86_400_000:
                    raise GuestError("deadline_expired")
                trace = request.get("trace")
                if type(trace) is not dict or not identifier(trace.get("trace_id")) or not identifier(trace.get("span_id")):
                    raise GuestError("invalid_trace")
                operation = request.get("operation")
                if type(operation) is not dict:
                    raise GuestError("invalid_operation")
                scope = request.get("scope")
                if operation.get("namespace") == "snakepit.resource":
                    if operation.get("ref") is not None:
                        raise GuestError("unapproved_export")
                    if self._router.trust_profile == "constrained_service":
                        raise GuestError("capability_unsupported")
                    proposed = operation.get("payload", {}).get("scope")
                    if operation.get("name") == "open_scope":
                        if scope is not None:
                            raise GuestError("invalid_scope")
                    elif scope is None or proposed != scope:
                        raise GuestError("invalid_scope")
                    started = True
                    result = self._resource(operation)
                else:
                    # External adapter preparation is trusted code, not proof of
                    # non-dispatch if it throws after a side effect.
                    if self._router.authorize(operation.get("namespace")) is not None:
                        if operation.get("ref") is not None:
                            raise GuestError("contract_adapter_profile_deferred")
                        started = True
                    prepared = self._prepare(scope, operation)
                    started = True
                    result = self._dispatch(scope, operation, transaction, prepared)
                validate(result)
                outcome.update(status="completed", value=result)
                if finalize is not None:
                    encoding = True
                    finalize(outcome)
                self._objects.update(transaction.pending)
            except Exception as error:
                code = error.code if isinstance(error, GuestError) else (
                    "reply_encoding_failed" if encoding else "python_exception")
                # No arbitrary repr/str hook or sensitive exception payload in
                # a channel error, even for trusted FFI by default.
                message = code
                details = {}
                if self.cleanup_failed:
                    details["cleanup_status"] = "failed"
                if transaction.advanced is not None:
                    code = "cursor_item_encoding_failed"
                    details.update(advanced=True, cursor_invalidated=True,
                                   cleanup_status=self._invalidate_advanced(scope, transaction))
                    message = "Cursor advanced but its item could not be published"
                outcome.update(status="completed" if started else "rejected", value=None,
                               error={"code": code, "message": message, "details": details})
                if finalize is not None:
                    finalize(outcome)
            finally:
                _TRACE.reset(token)
            return outcome
