"""Reviewed copied-only application assembly for the constrained live fixture.

Installed explicitly as site-packages/snakebridge_application.py. Its bytes are
part of the reviewed runtime profile and final deployment environment inventory.
"""
from snakebridge_guest.values import GuestError


class Summary:
    def namespaces(self):
        return ("app.foundation/1",)

    def prepare(self, name, payload):
        if name != "summarize" or type(payload) is not dict or set(payload) != {"values", "caption"}:
            raise GuestError("invalid_arguments")
        values, caption = payload["values"], payload["caption"]
        if (type(values) is not list or len(values) > 64 or
                any(type(value) is not int or not -100000 <= value <= 100000 for value in values) or
                type(caption) is not str or len(caption) > 64):
            raise GuestError("invalid_arguments")
        return tuple(values), caption

    def invoke(self, prepared):
        values, caption = prepared
        return {"count": len(values), "sum": sum(values), "ordered": sorted(values), "caption": caption}


def create_adapters(context):
    if context.access_profile != "constrained_service" or context.capabilities["scoped_buffer"]:
        raise ValueError("copied-only approved context required")
    return (Summary(),)
