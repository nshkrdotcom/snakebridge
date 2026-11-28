"""Explicit, bounded single-symbol observation. Callers choose trusted modules.

Observing a module never imports or enumerates its package tree. Static lookup
does not execute properties. A separate build runner must enforce a subprocess
time and output budget for live third-party resolution.
"""
import inspect

_MISSING = object()


def observe(owner, name):
    obj = inspect.getattr_static(owner, name, _MISSING)
    if obj is _MISSING:
        return {"status": "missing", "name": name}

    bound_receiver = False
    if isinstance(obj, staticmethod):
        kind, subject = "static", obj.__func__
    elif isinstance(obj, classmethod):
        kind, subject, bound_receiver = "class_method", obj.__func__, True
    elif isinstance(owner, type) and inspect.isfunction(obj):
        kind, subject, bound_receiver = "method", obj, True
    elif isinstance(obj, type):
        kind, subject = "constructor", obj
    elif isinstance(obj, property):
        return {"status": "observed", "kind": "property", "name": name}
    elif callable(obj):
        kind, subject = "function", obj
    else:
        return {"status": "observed", "kind": "constant", "name": name}

    info = {"status": "observed", "kind": kind, "name": name}
    try:
        params = list(inspect.signature(subject).parameters.values())
    except (TypeError, ValueError):
        return dict(info, signature="unknown")
    if bound_receiver:
        # *args consumes a receiver without removing its variadic calling form.
        if params and params[0].kind in (inspect.Parameter.POSITIONAL_ONLY,
                                         inspect.Parameter.POSITIONAL_OR_KEYWORD):
            params = params[1:]
    return dict(info, signature="inspect.signature", parameters=[
        {"name": p.name, "kind": p.kind.name,
         "default": "missing" if p.default is inspect.Parameter.empty else "present"}
        for p in params
    ])
