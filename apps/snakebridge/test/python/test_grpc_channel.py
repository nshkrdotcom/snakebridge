"""Live grpcio network tests. A missing grpcio/protobuf runtime is a skip, never a pass."""
import importlib.util
import time
import unittest


def dependencies_available():
    try:
        return bool(importlib.util.find_spec("grpc") and importlib.util.find_spec("google.protobuf"))
    except ModuleNotFoundError:
        return False


@unittest.skipUnless(dependencies_available(), "live gRPC NOT RUN: grpcio/protobuf unavailable")
class GRPCChannelTests(unittest.TestCase):
    def setUp(self):
        import grpc
        from snakebridge_channel.server import create_server
        from snakebridge_channel.protocol_pb2_grpc import EndpointStub
        self.grpc = grpc
        self.server, self.service, endpoint = create_server(trust_profile="trusted_dynamic", listen="127.0.0.1:0",
            worker_id="worker", token="fixture-token", insecure_loopback=True, session_ttl_ms=600)
        self.server.start()
        self.service.start()
        self.channel = grpc.insecure_channel(endpoint)
        grpc.channel_ready_future(self.channel).result(timeout=3)
        self.stub = EndpointStub(self.channel)
        self.metadata = [("authorization", "Bearer fixture-token")]

    def tearDown(self):
        self.channel.close()
        self.service.stop()
        self.server.stop(0).wait(timeout=3)

    def frame(self, body):
        from snakebridge_channel.protocol_pb2 import Frame
        from snakebridge_channel import wire
        return Frame(protocol=1, body=wire.encode_body(body))

    def body(self, frame):
        from snakebridge_channel import wire
        return wire.decode_body(frame.body)

    def hello(self, client_id="client"):
        return self.body(self.stub.Hello(self.frame(dict(client_id=client_id, worker_id="worker",
            session_ttl_ms=600, max_frame_bytes=8_388_608, body_contract="snakepit.body/3")), metadata=self.metadata, timeout=2))

    def invocation(self, hello, module="builtins", path="sum", args=None):
        from snakebridge_channel import wire
        request = dict(request_id="request", attempt_id="attempt", budget_ms=2000, scope=None,
            trace=dict(trace_id="trace", span_id="span", parent_span_id=None, metadata={"source": "wire-test"}),
            operation=dict(namespace="snakebridge.python/2", name="call",
                           ref=None, payload=dict(module=module, path=[path], args=args if args is not None else [[1, 2, 3]], kwargs={})))
        fence = {key: hello[key] for key in ("worker_id", "incarnation_id", "session_id")}
        return self.frame(dict(fence, request=wire.encode_request(request)))

    def test_authenticated_real_tcp_call_exclusivity_and_incarnation_fence(self):
        from snakebridge_channel import wire
        with self.assertRaises(self.grpc.RpcError) as failure:
            self.stub.Hello(self.frame(dict(client_id="client", worker_id="worker",
                session_ttl_ms=600, max_frame_bytes=8_388_608, body_contract="snakepit.body/3")), timeout=2)
        self.assertEqual(self.grpc.StatusCode.UNAUTHENTICATED, failure.exception.code())
        hello = self.hello()
        self.assertEqual(hello["session_id"], self.hello()["session_id"])
        with self.assertRaises(self.grpc.RpcError) as failure:
            self.hello("other")
        self.assertEqual(self.grpc.StatusCode.RESOURCE_EXHAUSTED, failure.exception.code())
        reply = self.body(self.stub.Invoke(self.invocation(hello), metadata=self.metadata, timeout=2))
        outcome = wire.decode_outcome(reply["outcome"])
        self.assertEqual("completed", outcome["status"])
        self.assertEqual(6, outcome["value"])
        self.assertEqual({"source": "wire-test"}, outcome["trace"]["metadata"])
        changed = dict(hello, incarnation_id="replacement")
        with self.assertRaises(self.grpc.RpcError) as failure:
            self.stub.Invoke(self.invocation(changed), metadata=self.metadata, timeout=2)
        self.assertEqual(self.grpc.StatusCode.FAILED_PRECONDITION, failure.exception.code())

    def test_renew_runs_while_python_is_active_and_close_never_kills_it(self):
        from snakebridge_channel import wire
        hello = self.hello()
        fence = {key: hello[key] for key in ("worker_id", "incarnation_id", "session_id")}
        operation = self.stub.Invoke.future(self.invocation(hello, "time", "sleep", [0.9]), metadata=self.metadata, timeout=2)
        for _ in range(5):
            time.sleep(0.15)
            renewal = self.body(self.stub.Renew(self.frame(fence), metadata=self.metadata, timeout=0.3))
            self.assertEqual(600, renewal["lease_ms"])
        self.assertFalse(operation.done())
        closing = self.body(self.stub.Close(self.frame(fence), metadata=self.metadata, timeout=0.3))
        self.assertTrue(closing["closing"])
        with self.assertRaises(self.grpc.RpcError):
            self.hello()
        outcome = wire.decode_outcome(self.body(operation.result())["outcome"])
        self.assertEqual("completed", outcome["status"])
        self.assertIsNone(outcome["error"])


if __name__ == "__main__":
    unittest.main()
