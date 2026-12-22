"""SnakeBridge's Python semantic adapter. Importing it starts no processes."""
from .values import Bytes, Extension, Handle, GuestError, validate
from .guest import Guest, current_trace

__all__ = ["Bytes", "Extension", "Handle", "GuestError", "Guest", "current_trace", "validate"]
