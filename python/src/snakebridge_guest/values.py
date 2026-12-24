"""Python representations of the neutral value contract owned by Snakepit core.

These are adapter-side values, not another wire schema. The transport translates
the core's tagged JSON values into these classes. Python-specific containers use
the explicit ``python`` extension namespace; ordinary maps are always user data.
"""
from dataclasses import asdict, dataclass
import math


class GuestError(ValueError):
    """A bounded semantic validation or resource error, identified by its code."""

    def __init__(self, code):
        self.code = str(code)
        super().__init__(self.code)


@dataclass(frozen=True)
class Bytes:
    data: bytes


@dataclass(frozen=True)
class Extension:
    namespace: str
    name: str
    value: object


@dataclass(frozen=True)
class Handle:
    authority_id: str
    authority_epoch: str
    domain_id: str
    domain_epoch: str
    scope_id: str
    scope_generation: int
    owner_id: str
    id: str
    kind: str


def identifier(value, max_bytes=256):
    if type(value) is not str or not 0 < len(value) <= max_bytes:
        return False
    try:
        return len(value.encode("utf-8")) <= max_bytes
    except UnicodeEncodeError:
        return False


def _integer_bytes(value, budget):
    budget = min(budget, 4096)
    sign = 1 if value < 0 else 0
    value = abs(value)
    if value == 0:
        return 1
    # Bound work before constructing a decimal-power comparator. Never change
    # Python's process-global integer/string conversion safety setting.
    if value.bit_length() > budget * 4:
        raise GuestError("value_limit")
    digits = max(1, ((value.bit_length() - 1) * 30103) // 100000 + 1)
    while value >= 10 ** digits:
        digits += 1
    while digits > 1 and value < 10 ** (digits - 1):
        digits -= 1
    if digits + sign > budget:
        raise GuestError("value_limit")
    return digits + sign


def validate(value, *, max_depth=32, max_items=10_000, max_bytes=1_048_576):
    """Bound an already decoded neutral value without executing Python hooks."""
    pending = [(value, 0)]
    remaining = max_items
    remaining_bytes = max_bytes
    while pending:
        node, depth = pending.pop()
        if type(node) is Handle:
            names = ("authority_id", "authority_epoch", "domain_id", "domain_epoch",
                     "scope_id", "owner_id", "id", "kind")
            if not all(identifier(getattr(node, name)) for name in names):
                raise GuestError("invalid_handle")
            if type(node.scope_generation) is not int or not 0 <= node.scope_generation <= 2**32 - 1:
                raise GuestError("invalid_handle")
            node = asdict(node)
        remaining -= 1
        if depth > max_depth or remaining < 0:
            raise GuestError("value_limit")
        if node is None:
            pass
        elif type(node) is bool:
            remaining_bytes -= 1
        elif type(node) is int:
            remaining_bytes -= _integer_bytes(node, remaining_bytes)
        elif type(node) is float:
            if not math.isfinite(node):
                raise GuestError("nonfinite_float")
            remaining_bytes -= 8
        elif type(node) is str:
            if len(node) > remaining_bytes:
                raise GuestError("value_limit")
            try:
                remaining_bytes -= len(node.encode("utf-8"))
            except UnicodeEncodeError:
                raise GuestError("invalid_text") from None
        elif type(node) is Bytes:
            if type(node.data) is not bytes:
                raise GuestError("invalid_bytes")
            remaining_bytes -= len(node.data)
        elif type(node) is Extension:
            if not identifier(node.namespace) or not identifier(node.name):
                raise GuestError("invalid_extension")
            remaining_bytes -= len(node.namespace.encode("utf-8")) + len(node.name.encode("utf-8"))
            pending.append((node.value, depth + 1))
        elif type(node) is list:
            if len(node) > remaining:
                raise GuestError("value_limit")
            pending.extend((item, depth + 1) for item in node)
        elif type(node) is dict:
            if len(node) > remaining or not all(type(key) is str for key in node):
                raise GuestError("invalid_map")
            for key, item in node.items():
                pending.append((key, depth + 1))
                pending.append((item, depth + 1))
        else:
            raise GuestError("unsupported_value")
        if remaining_bytes < 0:
            raise GuestError("value_limit")
    return None
