"""Exact versioned namespace registration; Guest owns settlement and resources."""
from typing import Protocol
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
        for adapter in adapters:
            for namespace in adapter.namespaces():
                if (not identifier(namespace) or not namespace.startswith("app.") or
                        namespace in self._routes or "/" not in namespace):
                    raise ValueError("invalid or duplicate adapter namespace")
                self._routes[namespace] = adapter

    @property
    def namespaces(self):
        return tuple(self._routes)

    def authorize(self, namespace):
        if type(namespace) is not str or namespace not in self._routes:
            raise GuestError("capability_unsupported")
        return self._routes[namespace]
