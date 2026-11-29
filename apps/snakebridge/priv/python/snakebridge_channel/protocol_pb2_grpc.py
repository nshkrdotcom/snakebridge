"""Real grpcio unary bindings for the canonical Snakepit Endpoint service.

This small adapter is authored, not claimed to be protoc output. Method names
and protobuf descriptors are checked by the schema equivalence gate.
"""
import grpc
from .protocol_pb2 import Frame

SERVICE = "snakepit.channel.Endpoint"
METHODS = ("Hello", "Invoke", "Close", "Renew")


class EndpointStub:
    def __init__(self, channel):
        for method in METHODS:
            setattr(self, method, channel.unary_unary(
                f"/{SERVICE}/{method}", request_serializer=Frame.SerializeToString,
                response_deserializer=Frame.FromString))


def add_EndpointServicer_to_server(servicer, server, *, maximum=8_388_608):
    def deserialize(data):
        if len(data) + 5 > maximum:
            raise ValueError("frame_limit")
        return Frame.FromString(data)

    def serialize(frame):
        data = frame.SerializeToString()
        if len(data) + 5 > maximum:
            raise ValueError("frame_limit")
        return data

    handlers = {name: grpc.unary_unary_rpc_method_handler(
        getattr(servicer, name), request_deserializer=deserialize,
        response_serializer=serialize) for name in METHODS}
    server.add_generic_rpc_handlers((grpc.method_handlers_generic_handler(SERVICE, handlers),))
