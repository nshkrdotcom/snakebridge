#!/usr/bin/env python3
"""Compare actual compiler descriptors, Python bindings and both BEAM builds."""
import argparse
import base64
import json
from pathlib import Path

from google.protobuf import descriptor_pb2
from snakebridge_channel.protocol_pb2 import DESCRIPTOR, Frame
from snakebridge_channel.protocol_pb2_grpc import EndpointStub, METHODS, SERVICE


def normalize(value):
    value = descriptor_pb2.FileDescriptorProto.FromString(value.SerializeToString())
    value.ClearField("source_code_info")
    for message in value.message_type:
        for field in message.field:
            field.ClearField("json_name")
    return value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("descriptor")
    parser.add_argument("authored")
    parser.add_argument("generated")
    args = parser.parse_args()
    descriptors = descriptor_pb2.FileDescriptorSet.FromString(Path(args.descriptor).read_bytes())
    canonical = next(file for file in descriptors.file if file.name == "snakepit_channel.proto")
    authored = descriptor_pb2.FileDescriptorProto.FromString(DESCRIPTOR.serialized_pb)
    assert normalize(canonical) == normalize(authored), "Python descriptor differs from canonical protoc schema"

    paths = []
    class Channel:
        def unary_unary(self, path, *, request_serializer, response_deserializer):
            paths.append(path)
            sample = Frame(protocol=1, body=b"{}")
            assert response_deserializer(request_serializer(sample)) == sample
            return path
    EndpointStub(Channel())
    assert paths == [f"/{SERVICE}/{method}" for method in METHODS]
    assert SERVICE == canonical.package + "." + canonical.service[0].name
    assert list(METHODS) == [method.name for method in canonical.service[0].method]

    beam_authored = json.loads(Path(args.authored).read_text())
    beam_generated = json.loads(Path(args.generated).read_text())
    assert beam_authored == beam_generated, "Authored Elixir DSL differs from actual protoc-generated modules"
    vectors = [base64.b64encode(Frame(protocol=protocol, body=body).SerializeToString()).decode()
               for protocol, body in ((0, b""), (1, b"{}"), (1, b"\x00\xff\x80"), (300, b"x" * 128))]
    assert vectors == beam_authored["vectors"], "Python and BEAM protobuf bytes differ"
    assert beam_authored["service"] == SERVICE
    assert {method["name"] for method in beam_authored["methods"]} == set(METHODS)
    assert not any(method["request_stream"] or method["response_stream"] for method in beam_authored["methods"])
    print("Canonical protoc descriptor, Python bindings and generated/authored BEAM vectors agree.")


if __name__ == "__main__":
    main()
