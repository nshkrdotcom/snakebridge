"""The explicit Python ABI2 profile behind the one neutral SDK2 driver.

This adapter owns neither transport nor a second object table. Guest stages all
language effects, the driver checks its final frame/grant, then commits once.
"""
from snakepit_guest.context import Refused
from .guest import Guest
from .values import GuestError, from_wire, to_wire, validate


def wire_error(error):
    return {"code": error["code"], "message": error["message"],
            "details": to_wire(error.get("details", {}))}


class Handler:
    def __init__(self, context, *, export_table=None, adapters=()):
        self.context = context
        self.guest = Guest(context.fence["worker_id"], context.fence["incarnation_id"],
                           capacity=context.limits["live_handles"],
                           scope_capacity=context.limits["scopes"],
                           trust_profile=context.access_profile,
                           adapters=adapters, export_table=export_table,
                           value_limits=(context.limits["value_nodes"], context.limits["value_bytes"], context.limits["value_depth"]),
                           release_batch_limit=context.limits["release_batch_handles"])

    def _scope(self, scope):
        if scope is None:
            return
        fence = self.context.fence
        if (type(scope) is not dict or scope.get("domain_id") != fence["worker_id"]
                or any(scope.get(key) != fence[key] for key in
                       ("authority_id", "authority_epoch", "domain_epoch"))):
            raise GuestError("stale_scope")

    def prepare(self, operation, scope):
        try:
            self._scope(scope)
            decoded = dict(operation, payload=from_wire(operation["payload"]))
            validate(decoded["payload"], max_items=self.context.limits["value_nodes"],
                     max_bytes=self.context.limits["value_bytes"], max_depth=self.context.limits["value_depth"])
            if operation["namespace"] == "snakepit.resource":
                name = operation["name"]
                if name == "open_scope":
                    self._scope(decoded["payload"])
                    decoded["payload"] = {"scope": decoded["payload"]}
                elif name == "release":
                    decoded["payload"] = {"scope": scope, "handles": decoded["payload"]}
                elif name == "close_scope":
                    decoded["payload"] = {"scope": scope}
                else:
                    raise GuestError("unsupported_operation")
            return decoded, scope, operation
        except (GuestError, ValueError, TypeError, KeyError) as error:
            code = error.code if isinstance(error, GuestError) else "invalid_operation"
            raise Refused(wire_error({"code": code, "message": code})) from None

    def invoke(self, prepared, budget_ms):
        operation, scope, wire = prepared
        staged = self.guest.stage_operation(operation, scope, budget_ms)
        outcome = staged.outcome
        if outcome["status"] == "rejected":
            self.guest.abort(staged)
            raise Refused(wire_error(outcome["error"]))
        if outcome["error"] is not None:
            return {"type": "null"}, wire_error(outcome["error"]), staged
        try:
            value = wire["payload"] if operation["namespace"] == "snakepit.resource" and operation["name"] == "open_scope" else to_wire(outcome["value"])
            return value, None, staged
        except BaseException:
            self.guest.abort(staged)
            raise

    def commit(self, staged):
        self.guest.commit(staged[2])

    def abort(self, staged):
        return self.guest.abort(staged[2])

    def close_all(self):
        return self.guest.close_all()
