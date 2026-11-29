"""Authenticated gRPC channel for the SnakeBridge guest.

Importing this package has no I/O or process effect. Run ``python -m
snakebridge_channel`` to start an explicitly configured endpoint.
"""

PROTOCOL = 1
MAX_FRAME_BYTES = 8_388_608
