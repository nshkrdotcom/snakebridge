"""Bounded safe, uncompressed ETF for JSON-shaped offline observations.

Only nil/boolean atoms are emitted. Names remain UTF-8 binaries, so the safe
Elixir decoder never creates atoms from observed Python symbols.
"""
import argparse
import json
import math
import struct

MAX_BYTES = 16_777_216
MAX_DEPTH = 64
MAX_NODES = 1_000_000
MAX_INTEGER_BITS = 4096


class _Encoder:
    def __init__(self):
        self.output = bytearray()
        self.nodes = MAX_NODES

    def append(self, data):
        if len(data) > MAX_BYTES - len(self.output):
            raise ValueError("output_limit")
        self.output.extend(data)

    def term(self, value, depth):
        self.nodes -= 1
        if depth > MAX_DEPTH or self.nodes < 0:
            raise ValueError("value_limit")
        if value is None or type(value) is bool:
            atom = b"nil" if value is None else (b"true" if value else b"false")
            self.append(b"w" + bytes([len(atom)]) + atom)
        elif type(value) is int:
            if value.bit_length() > MAX_INTEGER_BITS:
                raise ValueError("integer_limit")
            if 0 <= value <= 255:
                self.append(b"a" + bytes([value]))
            elif -(2**31) <= value < 2**31:
                self.append(b"b" + struct.pack(">i", value))
            else:
                length = max(1, (abs(value).bit_length() + 7) // 8)
                header = b"n" + bytes([length]) if length < 256 else b"o" + struct.pack(">I", length)
                self.append(header + bytes([int(value < 0)]))
                self.append(abs(value).to_bytes(length, "little"))
        elif type(value) is float and math.isfinite(value):
            self.append(b"F" + struct.pack(">d", value))
        elif type(value) is str:
            # Count before allocation, including invalid Unicode scalar values.
            remaining = MAX_BYTES - len(self.output) - 5
            if len(value) > remaining:
                raise ValueError("output_limit")
            length = 0
            for char in value:
                scalar = ord(char)
                if 0xD800 <= scalar <= 0xDFFF:
                    raise ValueError("invalid_text")
                length += 1 if scalar < 128 else 2 if scalar < 2048 else 3 if scalar < 65536 else 4
                if length > remaining:
                    raise ValueError("output_limit")
            self.append(b"m" + struct.pack(">I", length))
            for start in range(0, len(value), 8192):
                self.append(value[start:start + 8192].encode("utf-8"))
        elif type(value) is list:
            if len(value) > self.nodes:
                raise ValueError("node_limit")
            if value:
                self.append(b"l" + struct.pack(">I", len(value)))
                for item in value:
                    self.term(item, depth + 1)
            self.append(b"j")
        elif type(value) is dict:
            if len(value) * 2 > self.nodes or not all(type(key) is str for key in value):
                raise ValueError("map_limit")
            self.append(b"t" + struct.pack(">I", len(value)))
            for key in sorted(value):
                self.term(key, depth + 1)
                self.term(value[key], depth + 1)
        else:
            raise ValueError("unsupported_offline_value")


def encode(value):
    encoder = _Encoder()
    encoder.append(b"\x83")
    encoder.term(value, 0)
    return bytes(encoder.output)


def _integer(text):
    if len(text) > 1235:
        raise ValueError("integer_limit")
    value = int(text)
    if value.bit_length() > MAX_INTEGER_BITS:
        raise ValueError("integer_limit")
    return value


def _constant(_text):
    raise ValueError("nonfinite_number")


def _pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate_key")
        result[key] = value
    return result


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False, description="Convert bounded JSON data to uncompressed ETF")
    parser.add_argument("input")
    parser.add_argument("output")
    options = parser.parse_args()
    try:
        with open(options.input, "rb") as stream:
            data = stream.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise ValueError("input_limit")
        value = json.loads(data, parse_int=_integer, parse_constant=_constant, object_pairs_hook=_pairs)
        result = encode(value)
    except (ValueError, RecursionError, OSError):
        raise SystemExit("invalid_or_excessive_observation") from None
    # Failed conversion never creates a partial output artifact.
    with open(options.output, "xb") as stream:
        stream.write(result)


if __name__ == "__main__":
    main()
