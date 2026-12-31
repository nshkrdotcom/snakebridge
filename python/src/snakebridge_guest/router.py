"""Exact versioned namespace registration; Guest owns settlement and resources."""
from typing import Protocol
import re
from .values import GuestError, identifier

REFLECTION = "snakebridge.python/2"
RESOURCE = "snakepit.resource"

class GuestAdapter(Protocol):
    def namespaces(self) -> tuple[str, ...]: ...
    def prepare(self, name, payload): ...
    def invoke(self, prepared): ...

class GuestRouter:
    def __init__(self, trust_profile, adapters):
        if trust_profile not in ("contract_bound", "trusted_dynamic", "constrained_service"):
            raise ValueError("invalid trust profile")
        self.trust_profile = trust_profile
        self._routes = {}
        if trust_profile in ("contract_bound", "trusted_dynamic"):
            self._routes[REFLECTION] = None
        if adapters and trust_profile != "constrained_service":
            raise ValueError("application adapters require a constrained service")
        if type(adapters) not in (tuple, list) or len(adapters) > 64:
            raise ValueError("bounded static application adapters required")
        for adapter in adapters:
            namespaces = adapter.namespaces()
            if type(namespaces) not in (tuple, list) or not 1 <= len(namespaces) <= 64:
                raise ValueError("bounded application namespaces required")
            for namespace in namespaces:
                if (not identifier(namespace) or not re.fullmatch(r"app\.[A-Za-z0-9][A-Za-z0-9_.-]{0,127}/[1-9][0-9]{0,8}", namespace) or
                        namespace in self._routes or len(self._routes) >= 64):
                    raise ValueError("invalid or duplicate adapter namespace")
                self._routes[namespace] = adapter

    @property
    def namespaces(self):
        return tuple(self._routes)

    def authorize(self, namespace):
        if type(namespace) is not str or namespace not in self._routes:
            raise GuestError("capability_unsupported")
        return self._routes[namespace]
