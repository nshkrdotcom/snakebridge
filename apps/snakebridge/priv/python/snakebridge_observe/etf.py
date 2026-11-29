"""Encode JSON-shaped offline observations as safe, uncompressed Erlang terms.

Only nil/boolean atoms are emitted. Keys and all user names remain UTF-8 binaries,
so Elixir's safe decoder does not create atoms from Python symbol names.
"""
import argparse
import json
import math
import struct


def encode(value):
    return b"\x83" + _term(value)


def _term(value):
    if value is None or type(value) is bool:
        atom = b"nil" if value is None else (b"true" if value else b"false")
        return b"w" + bytes([len(atom)]) + atom
    if type(value) is int:
        if 0 <= value <= 255:
            return b"a" + bytes([value])
        if -(2 ** 31) <= value < 2 ** 31:
            return b"b" + struct.pack(">i", value)
        digits = abs(value).to_bytes(max(1, (abs(value).bit_length() + 7) // 8), "little")
        header = b"n" + bytes([len(digits)]) if len(digits) < 256 else b"o" + struct.pack(">I", len(digits))
        return header + bytes([1 if value < 0 else 0]) + digits
    if type(value) is float and math.isfinite(value):
        return b"F" + struct.pack(">d", value)
    if type(value) is str:
        data = value.encode("utf-8")
        return b"m" + struct.pack(">I", len(data)) + data
    if type(value) is list:
        return b"l" + struct.pack(">I", len(value)) + b"".join(_term(item) for item in value) + b"j"
    if type(value) is dict and all(type(key) is str for key in value):
        return b"t" + struct.pack(">I", len(value)) + b"".join(_term(key) + _term(value[key]) for key in sorted(value))
    raise ValueError("unsupported_offline_value")


def main():
    parser = argparse.ArgumentParser(description="Convert bounded JSON data to uncompressed ETF")
    parser.add_argument("input")
    parser.add_argument("output")
    options = parser.parse_args()
    with open(options.input, "rb") as stream:
        data = stream.read(16_777_217)
    if len(data) > 16_777_216:
        raise SystemExit("input_limit")
    result = encode(json.loads(data))
    if len(result) > 16_777_216:
        raise SystemExit("output_limit")
    with open(options.output, "xb") as stream:
        stream.write(result)


if __name__ == "__main__":
    main()
