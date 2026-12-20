"""Authenticated, bounded gRPC endpoint; session authority is independent of TCP."""
from concurrent.futures import ThreadPoolExecutor
import hmac
import hashlib
import threading
import time
from uuid import uuid4

import grpc

from snakebridge_guest import Guest
from snakebridge_guest.values import identifier
from . import MAX_FRAME_BYTES, PROTOCOL
from .lease import Lease, LeaseError
from .protocol_pb2 import Frame
from .protocol_pb2_grpc import add_EndpointServicer_to_server
from . import wire


def valid_identifier(value):
    try:
        return identifier(value)
    except UnicodeError:
        return False


def split_endpoint(endpoint):
    if type(endpoint) is not str:
        raise ValueError("endpoint must be HOST:PORT")
    host, separator, port = endpoint.rpartition(":")
    host = host.removeprefix("[").removesuffix("]")
    if not separator or not host or not port.isascii() or not port.isdigit() or not 0 <= int(port) <= 65535:
        raise ValueError("endpoint must be HOST:PORT")
    if "/" in host or "@" in host or any(char.isspace() for char in host):
        raise ValueError("invalid endpoint host")
    return host, int(port)


def read_token(path):
    with open(path, "rb") as handle:
        data = handle.read(4098)
    token = data.rstrip(b"\r\n")
    if not 1 <= len(token) <= 4096 or any(char < 33 or char > 126 for char in token):
        raise ValueError("token file must contain one bounded printable ASCII token")
    return token.decode("ascii")


class Endpoint:
    def __init__(self, *, worker_id, token, ttl_ms=30_000, maximum=MAX_FRAME_BYTES,
                 incarnation_id=None, guest=None, clock=time.monotonic,
                 trust_profile="contract_bound", adapters=(), environment_claims=None, launch_secret=None, export_table=None):
        if not valid_identifier(worker_id):
            raise ValueError("invalid worker identity")
        self.worker_id = worker_id
        self.incarnation_id = incarnation_id or uuid4().hex
        self._token = "Bearer " + token
        if launch_secret is not None and (type(launch_secret) is not bytes or len(launch_secret) != 32):
            raise ValueError("invalid launch credential")
        self._launch_secret = launch_secret
        self.maximum = maximum
        self._clock = clock
        self._lease = Lease(ttl_ms=ttl_ms)
        self._guest = guest or Guest(worker_id, self.incarnation_id, trust_profile=trust_profile,
                                     adapters=adapters, export_table=export_table, environment_claims=environment_claims)
        self._guest_lock = threading.Lock()
        self._stop = threading.Event()
        self._sweeper = threading.Thread(target=self._sweep, name="snakebridge-session-lease", daemon=True)

    def start(self):
        self._sweeper.start()

    def stop(self):
        self._stop.set()

    def _sweep(self):
        interval = min(1.0, self._lease.ttl_ms / 3000)
        while not self._stop.wait(interval):
            self._maybe_cleanup()

    def _maybe_cleanup(self):
        session_id = self._lease.claim_cleanup(self._clock())
        if session_id is not None:
            # At most one cleanup thread exists per guest. Finalizers can hang;
            # the lease remains cleaning and cannot be handed to another owner.
            threading.Thread(target=self._cleanup, args=(session_id,),
                             name="snakebridge-session-cleanup", daemon=True).start()

    def _cleanup(self, session_id):
        success = False
        try:
            with self._guest_lock:
                self._guest.close_all()
            success = True
        except BaseException:
            # Keep the unfinished obligations quarantined. No user exception,
            # token, argument or filesystem credential is written to logs.
            pass
        finally:
            self._lease.cleanup_finished(session_id, success)

    def _authenticate(self, context):
        credentials = [item.value for item in context.invocation_metadata() if item.key == "authorization"]
        try:
            valid = len(credentials) == 1 and isinstance(credentials[0], str) and hmac.compare_digest(
                credentials[0].encode("ascii"), self._token.encode("ascii"))
        except UnicodeError:
            valid = False
        if not valid:
            context.abort(grpc.StatusCode.UNAUTHENTICATED, "authentication required")

    def _body(self, frame, context):
        self._authenticate(context)
        if frame.protocol != PROTOCOL or frame.ByteSize() + 5 > self.maximum:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "unsupported or oversized frame")
        try:
            return wire.decode_body(frame.body, maximum=self.maximum)
        except wire.WireError:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "invalid frame")

    def _fence(self, body, context):
        if body.get("worker_id") != self.worker_id or body.get("incarnation_id") != self.incarnation_id or not valid_identifier(body.get("session_id")):
            context.abort(grpc.StatusCode.FAILED_PRECONDITION, "peer or session fence changed")
        return body["session_id"]

    def _envelope(self, session_id, **body):
        return dict(worker_id=self.worker_id, incarnation_id=self.incarnation_id,
                    session_id=session_id, **body)

    def _frame(self, body):
        return Frame(protocol=PROTOCOL, body=wire.encode_body(body, maximum=self.maximum))

    def Hello(self, frame, context):
        body = self._body(frame, context)
        expected = {"client_id", "worker_id", "session_ttl_ms", "max_frame_bytes", "body_contract"}
        if self._launch_secret is not None:
            expected.add("launch_challenge")
            if body.get("launch_challenge") != body.get("client_id"):
                context.abort(grpc.StatusCode.FAILED_PRECONDITION, "launch authentication required")
        if set(body) != expected or not valid_identifier(body.get("client_id")) or body.get("worker_id") != self.worker_id:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "invalid hello identity")
        if body["body_contract"] != "snakepit.body/3":
            context.abort(grpc.StatusCode.FAILED_PRECONDITION, "unsupported body contract")
        if body["session_ttl_ms"] != self._lease.ttl_ms or body["max_frame_bytes"] != self.maximum:
            context.abort(grpc.StatusCode.FAILED_PRECONDITION, "configured channel limits differ")
        if not context.is_active():
            context.abort(grpc.StatusCode.DEADLINE_EXCEEDED, "hello deadline elapsed")
        self._maybe_cleanup()
        try:
            hello = self._lease.open(body["client_id"], self._clock())
        except LeaseError:
            context.abort(grpc.StatusCode.RESOURCE_EXHAUSTED, "guest session unavailable")
        # No resources have been created if the Hello reply is lost. Its lease
        # expires monotonically; a second Hello never steals that session.
        reply = self._envelope(hello["session_id"], lease_ms=hello["lease_ms"],
            max_frame_bytes=self.maximum, body_contract="snakepit.body/3", capabilities=wire.encode_value(self._guest.capabilities))
        if self._launch_secret is not None:
            fields = (body["launch_challenge"], self.worker_id, self.incarnation_id, hello["session_id"])
            data = b"".join(len(raw).to_bytes(4, "big") + raw for raw in (field.encode("utf-8") for field in fields))
            reply["launch_proof"] = hmac.new(self._launch_secret, data, hashlib.sha256).hexdigest()
        return self._frame(reply)

    def Renew(self, frame, context):
        body = self._body(frame, context)
        session_id = self._fence(body, context)
        if set(body) != {"worker_id", "incarnation_id", "session_id"}:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "invalid renewal")
        try:
            lease_ms = self._lease.renew(session_id, self._clock())
        except LeaseError:
            context.abort(grpc.StatusCode.FAILED_PRECONDITION, "session lost")
        return self._frame(self._envelope(session_id, lease_ms=lease_ms))

    def Close(self, frame, context):
        body = self._body(frame, context)
        session_id = self._fence(body, context)
        if set(body) != {"worker_id", "incarnation_id", "session_id"}:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "invalid close")
        try:
            self._lease.close(session_id, now=self._clock())
        except LeaseError:
            context.abort(grpc.StatusCode.FAILED_PRECONDITION, "session lost")
        self._maybe_cleanup()
        return self._frame(self._envelope(session_id, closing=True))

    def _rejected(self, request, code):
        return dict(status="rejected", request_id=request["request_id"], attempt_id=request["attempt_id"],
            trace=request["trace"], value=None, error={"code": code, "message": "", "details": {}},
            worker={"worker_id": self.worker_id, "incarnation_id": self.incarnation_id})

    def Invoke(self, frame, context):
        arrived = self._clock()
        body = self._body(frame, context)
        session_id = self._fence(body, context)
        if set(body) != {"worker_id", "incarnation_id", "session_id", "request"}:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "invalid invocation")
        try:
            request = wire.decode_request(body["request"])
        except wire.WireError:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, "invalid request")
        remaining = request["budget_ms"] - max(0, int((self._clock() - arrived) * 1000))
        grpc_remaining = context.time_remaining()
        if grpc_remaining is not None:
            remaining = min(remaining, int(grpc_remaining * 1000))
        if remaining <= 0 or not context.is_active():
            outcome = self._rejected(request, "deadline_exceeded")
            return self._frame(self._envelope(session_id, outcome=wire.encode_outcome(outcome)))
        request["budget_ms"] = remaining
        try:
            self._lease.begin(session_id, self._clock())
        except LeaseError as error:
            outcome = self._rejected(request, error.code)
            return self._frame(self._envelope(session_id, outcome=wire.encode_outcome(outcome)))
        encoded = []

        def finalize(outcome):
            # The semantic guest commits newly exported handles only after this
            # whole response frame passes. Sending happens after commit.
            body = wire.encode_body(self._envelope(session_id, outcome=wire.encode_outcome(outcome)), maximum=self.maximum)
            encoded[:] = [body]

        try:
            with self._guest_lock:
                if not context.is_active():
                    finalize(self._rejected(request, "deadline_exceeded"))
                else:
                    self._guest.execute(request, finalize=finalize)
                    if getattr(self._guest, "cleanup_failed", False):
                        self._lease.close(session_id, unsafe=True)
            if not encoded:
                raise wire.WireError("missing_outcome")
            if not context.is_active():
                self._lease.close(session_id, unsafe=True)
            return Frame(protocol=PROTOCOL, body=encoded[0])
        except BaseException:
            # An unobserved or unencodable result never becomes a new dispatch
            # opportunity. Close is logical only; arbitrary Python may persist.
            self._lease.close(session_id, unsafe=True)
            context.abort(grpc.StatusCode.INTERNAL, "invocation result unavailable")
        finally:
            self._lease.finish(session_id)
            self._maybe_cleanup()


def create_server(*, listen, worker_id, token, tls_cert=None, tls_key=None,
                  client_ca=None, insecure_loopback=False, session_ttl_ms=30_000,
                  max_frame_bytes=MAX_FRAME_BYTES, maximum_concurrent_rpcs=32,
                  guest=None, incarnation_id=None, trust_profile="contract_bound",
                  adapters=(), environment_claims=None, launch_secret=None, export_table=None):
    host, port = split_endpoint(listen)
    if type(max_frame_bytes) is not int or not 4096 <= max_frame_bytes <= MAX_FRAME_BYTES:
        raise ValueError("frame limit must be between 4096 and 8388608 bytes")
    if type(maximum_concurrent_rpcs) is not int or not 2 <= maximum_concurrent_rpcs <= 128:
        raise ValueError("maximum_concurrent_rpcs must be between 2 and 128")
    if insecure_loopback:
        if host not in ("127.0.0.1", "::1") or tls_cert or tls_key or client_ca:
            raise ValueError("insecure mode is an explicit literal-loopback fixture only")
    elif not tls_cert or not tls_key:
        raise ValueError("TLS certificate and key are required")
    service = Endpoint(worker_id=worker_id, token=token, ttl_ms=session_ttl_ms,
                       maximum=max_frame_bytes, guest=guest, incarnation_id=incarnation_id,
                       trust_profile=trust_profile, adapters=adapters, export_table=export_table, environment_claims=environment_claims, launch_secret=launch_secret)
    server = grpc.server(ThreadPoolExecutor(max_workers=8, thread_name_prefix="snakebridge-rpc"),
        maximum_concurrent_rpcs=maximum_concurrent_rpcs,
        options=[("grpc.max_receive_message_length", max_frame_bytes - 5),
                 ("grpc.max_send_message_length", max_frame_bytes - 5),
                 ("grpc.max_metadata_size", 8192)], compression=grpc.Compression.NoCompression)
    add_EndpointServicer_to_server(service, server, maximum=max_frame_bytes)
    if insecure_loopback:
        bound_port = server.add_insecure_port(listen)
    else:
        with open(tls_key, "rb") as handle:
            private_key = handle.read()
        with open(tls_cert, "rb") as handle:
            certificate_chain = handle.read()
        roots = None
        if client_ca:
            with open(client_ca, "rb") as handle:
                roots = handle.read()
        credentials = grpc.ssl_server_credentials([(private_key, certificate_chain)],
            root_certificates=roots, require_client_auth=bool(client_ca))
        bound_port = server.add_secure_port(listen, credentials)
    if not bound_port:
        raise ValueError("gRPC endpoint could not bind")
    endpoint = f"[{host}]:{bound_port}" if ":" in host else f"{host}:{bound_port}"
    return server, service, endpoint
