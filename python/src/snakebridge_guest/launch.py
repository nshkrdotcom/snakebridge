"""One-shot installed entry point. Policy and routes are approved local inputs.

No factory is selected by a request, and no deployment hashes its own seal.
The lifecycle owner starts a fresh process for a later session.
"""
import hashlib
import json
import os
from pathlib import Path
import sys
import stat
from types import ModuleType
from snakepit_guest import serve
from snakepit_guest.context import Complete, GuestDescriptor
from snakepit_guest.transport import TLSCredentials, TransportConfig


def _object(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError("duplicate metadata key")
        result[key] = value
    return result


def _read(path, maximum=1_048_576):
    path = Path(path)
    if not path.is_absolute() or any(part in (".", "..") for part in path.parts):
        raise ValueError("invalid installation path")
    for parent in (*reversed(path.parents), path):
        info = parent.lstat()
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0):
            raise ValueError("installation link")
        if parent != path and not stat.S_ISDIR(info.st_mode):
            raise ValueError("installation ancestor")
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_size > maximum:
        raise ValueError("metadata limit")
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    descriptor = os.open(path, flags)
    with os.fdopen(descriptor, "rb") as stream:
        actual = os.fstat(stream.fileno())
        if not stat.S_ISREG(actual.st_mode) or (actual.st_dev, actual.st_ino) != (info.st_dev, info.st_ino):
            raise ValueError("installation changed")
        value = stream.read(maximum + 1)
        final = os.fstat(stream.fileno())
    if len(value) != info.st_size or len(value) > maximum or final.st_size != info.st_size or final.st_mtime_ns != info.st_mtime_ns:
        raise ValueError("metadata changed")
    return value


def _json(data):
    return json.loads(data, object_pairs_hook=_object,
                      parse_constant=lambda _: (_ for _ in ()).throw(ValueError("nonfinite metadata")))


def configuration(manifest_path, approved_pin, transport_path):
    raw = _read(manifest_path)
    if hashlib.sha256(raw).hexdigest() != approved_pin:
        raise ValueError("deployment pin")
    manifest = _json(raw)
    if set(manifest) != {"schema", "language", "target", "contracts", "provenance", "handler",
                         "files", "executable_sha256", "environment"} or type(manifest["schema"]) is not int or manifest["schema"] != 3 or manifest["language"] != "python":
        raise ValueError("deployment schema")
    contracts = manifest["contracts"]
    if set(contracts) != {"guest_message", "value_encoding", "handler_abi", "binding_abi"} or contracts["guest_message"] != 4 or contracts["value_encoding"] != "pg3/1" or contracts["handler_abi"] != "snakepit.handler/2":
        raise ValueError("deployment contracts")
    abi = contracts["binding_abi"]
    provenance = manifest["provenance"]
    if set(provenance) != {"plan_id", "plan_schema", "compiler_id", "pit_guest_sdk_version", "bridge_guest_sdk_version"} or provenance["plan_schema"] != "snakebridge.surface/3" or provenance["compiler_id"] != "snakebridge.compiler/5" or provenance["pit_guest_sdk_version"] != "0.15.0" or provenance["bridge_guest_sdk_version"] != "0.19.0":
        raise ValueError("deployment provenance")
    plan_id = provenance["plan_id"]
    if type(plan_id) is not str or len(plan_id) != 64 or any(c not in "0123456789abcdef" for c in plan_id):
        raise ValueError("plan identity")
    policy = manifest["handler"]
    if type(policy) is not dict or set(policy) != {"allowed_access_profiles", "capabilities", "supported_limits", "configured_hard_ms", "session_principal_policy_ref"} or len(policy["allowed_access_profiles"]) != 1:
        raise ValueError("handler policy")
    profile = policy["allowed_access_profiles"][0]
    if (abi, profile) not in (("snakebridge.owned/3", "contract_bound"),
            ("snakebridge.python/2", "contract_bound"),
            ("snakebridge.python/2", "trusted_dynamic"),
            ("snakebridge.python/2", "constrained_service")):
        raise ValueError("closed installed profile")
    files = manifest["files"]
    generated = profile == "contract_bound"
    if set(files) != ({"wrapper.ex", "exports.json"} if generated else set()):
        raise ValueError("profile file set")
    root = Path(manifest_path).parent
    for name, expected in files.items():
        if hashlib.sha256(_read(root / name, 16_777_216)).hexdigest() != expected:
            raise ValueError("deployment file changed")
    release = files["exports.json"] if generated else hashlib.sha256(
        b"snakebridge.runtime-release/1\0" + plan_id.encode("ascii")).hexdigest()
    descriptor = GuestDescriptor(release, approved_pin, 3, 4, **policy)
    if abi == "snakebridge.owned/3" and (descriptor.supported_limits["live_handles"] > 32 or descriptor.supported_limits["scopes"] > 1):
        raise ValueError("linked resource policy")
    config = _json(_read(transport_path, 65_536))
    allowed = {"kind", "role", "endpoint_host", "bind_address", "advertised_host", "port", "peer_name",
        "credentials", "readiness_ms", "connect_timeout_ms", "handshake_timeout_ms", "cleanup_ms",
        "principal_policies", "bootstrap", "qualified_linked_custody"}
    if type(config) is not dict or not set(config) <= allowed or not {"kind", "principal_policies"} <= set(config):
        raise ValueError("installation transport")
    if "credentials" in config:
        credentials = config["credentials"]
        if type(credentials) is not dict or set(credentials) != {"certificate", "private_key", "trust_roots"}:
            raise ValueError("installation trust")
        if any(type(p) is not str or not os.path.isabs(p) for p in credentials.values()):
            raise ValueError("installation trust paths")
        config["credentials"] = TLSCredentials(**credentials)
    transport = TransportConfig(**config)
    if descriptor.session_principal_policy_ref not in transport.principal_policies:
        raise ValueError("missing installation principal policy")
    assembly = _assembly_source(manifest["environment"], Path(__file__).absolute().parent.parent) if profile == "constrained_service" else None
    return descriptor, transport, abi, profile, root, assembly


def _assembly_source(environment, site):
    if (type(environment) is not dict or set(environment) != {"site", "files"}
            or type(environment["files"]) is not dict):
        raise ValueError("application installation evidence")
    name = "snakebridge_application.py"
    expected = environment["files"].get(name)
    if (type(expected) is not str or len(expected) != 64
            or any(c not in "0123456789abcdef" for c in expected)):
        raise ValueError("application source commitment")
    # Fixed assembly identity. Nothing received from a peer or selected in a
    # manifest names a module/factory. Reading approved bytes is not import.
    source = Path(site) / name
    body = _read(source, 16_777_216)
    if hashlib.sha256(body).hexdigest() != expected:
        raise ValueError("application source changed")
    return source, body


def _application_adapters(context, assembly):
    if context.access_profile != "constrained_service" or assembly is None:
        raise ValueError("application factory profile")
    if "snakebridge_application" in sys.modules:
        raise ValueError("application assembly already loaded")
    source, body = assembly
    module = ModuleType("snakebridge_application")
    module.__file__, module.__package__ = str(source), ""
    sys.modules[module.__name__] = module
    # This is authenticated, one-use factory execution. Import/constructor
    # effects belong to that factory; they cannot be triggered during planning,
    # descriptor checking, failed Hello, or a repeated SDK session.
    exec(compile(body, str(source), "exec"), module.__dict__)
    factory = module.__dict__.get("create_adapters")
    if not callable(factory):
        raise ValueError("application factory missing")
    adapters = factory(context)
    if type(adapters) is not tuple or not 1 <= len(adapters) <= 64:
        raise ValueError("application factory result")
    return adapters


def run(manifest_path, approved_pin, transport_path):
    descriptor, transport, abi, profile, root, assembly = configuration(manifest_path, approved_pin, transport_path)
    if abi == "snakebridge.owned/3":
        from .linked import Handler
        factory = lambda context: Handler(root / "exports.json", context)
    else:
        from .reflection import Handler
        table = _json(_read(root / "exports.json")) if profile == "contract_bound" else None
        factory = lambda context: Handler(context, export_table=table,
            adapters=_application_adapters(context, assembly) if profile == "constrained_service" else ())
    result = serve(descriptor, factory, transport=transport)
    if result.reason == "closed" and type(result.cleanup) is Complete:
        return 0
    # Closed SDK values only; no foreign text, credentials or protocol stdout.
    sys.stderr.write("snakebridge termination=" + result.reason + " cleanup=" + type(result.cleanup).__name__ + "\n")
    return 1


def main():
    if len(sys.argv) != 4:
        sys.stderr.write("snakebridge invalid installation arguments\n")
        return 2
    try:
        return run(*sys.argv[1:])
    except (ValueError, TypeError, KeyError, OSError, json.JSONDecodeError):
        sys.stderr.write("snakebridge installation rejected\n")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
