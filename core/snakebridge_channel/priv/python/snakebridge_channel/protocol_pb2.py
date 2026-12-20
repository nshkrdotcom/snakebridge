"""Standard protobuf descriptor for Snakepit's canonical channel schema.

Authored with protobuf's public descriptor API because protoc was unavailable
in the authoring environment. This is not labelled generated output. Run the
schema equivalence gate against Snakepit's canonical .proto before release.
"""
from google.protobuf import descriptor_pb2, descriptor_pool, message_factory

_file = descriptor_pb2.FileDescriptorProto()
_file.name = "snakepit_channel.proto"
_file.package = "snakepit.channel"
_file.syntax = "proto3"
_frame = _file.message_type.add()
_frame.name = "Frame"
for name, number, field_type in (("protocol", 1, 13), ("body", 2, 12)):
    field = _frame.field.add()
    field.name = name
    field.number = number
    field.label = descriptor_pb2.FieldDescriptorProto.LABEL_OPTIONAL
    field.type = field_type
_service = _file.service.add()
_service.name = "Endpoint"
for name in ("Hello", "Invoke", "Close", "Renew"):
    method = _service.method.add()
    method.name = name
    method.input_type = ".snakepit.channel.Frame"
    method.output_type = ".snakepit.channel.Frame"

DESCRIPTOR = descriptor_pool.Default().AddSerializedFile(_file.SerializeToString())
Frame = message_factory.GetMessageClass(DESCRIPTOR.message_types_by_name["Frame"])
Frame.__module__ = __name__
