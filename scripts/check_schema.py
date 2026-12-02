#!/usr/bin/env python3
"""Compare actual compiler descriptors, Python bindings and the checked-in BEAM binding."""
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
    parser.add_argument("beam")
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

    beam = json.loads(Path(args.beam).read_text())
    vectors = [base64.b64encode(Frame(protocol=protocol, body=body).SerializeToString()).decode()
               for protocol, body in ((0, b""), (1, b"{}"), (1, b"\x00\xff\x80"), (300, b"x" * 128))]
    assert vectors == beam["vectors"], "Python and BEAM protobuf bytes differ"
    assert beam["service"] == SERVICE
    assert {method["name"] for method in beam["methods"]} == set(METHODS)
    assert not any(method["request_stream"] or method["response_stream"] for method in beam["methods"])
    print("Canonical protoc descriptor, Python bindings and generated BEAM vectors agree.")


if __name__ == "__main__":
    main()
