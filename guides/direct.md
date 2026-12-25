# Generated calls

Install snakebridge and snakepit_sub for VM-bound clients. For Independent clients select snakepit_sub_ind instead. Both can be present. Use [the contract consumer](contract_development.md) to prepare a trusted target and keep its pin and directory protected together.

```elixir
{:ok, profile} = SnakeBridge.Launch.profile("generated/releases", "python", PyExample.digest())
custody = %{provider: Snakepit.Sub.Binding}
{:ok, pid} = SnakeBridge.Direct.start_link(profile: profile, custody: custody)
try do
  :ok = SnakeBridge.Direct.await_ready(pid, 10_000)
  {:ok, ctx} = SnakeBridge.Direct.context(pid)
  {:ok, 3.0} = PyExample.sqrt(ctx, 9)
  receipt = PyExample.factorial_outcome(ctx, 5)
  {:ok, 120} = SnakeBridge.Result.project(receipt)
after
  {:ok, %{cleanup: {:confirmed, _}}} = SnakeBridge.Direct.stop(pid)
end
```

Use a pinned worker with or without pooling. `SnakeBridge.start_link(pool: false, ...)`
selects Direct. Automatic `pool: true` provisioning remains unsupported. Add
snakepit_pool and explicitly compose `Snakepit.Pool` with ready members and
`SnakeBridge.context/2` to schedule them. See [the full consumer](../integration/contracts/full.exs). Schedulers never own a guest or its live handles. For registered targets, add snakepit_runtime and select the resolver explicitly.

On Windows use the prepared paths in `integration/contracts/paths.exs` and expect `:strong` Job evidence.

On Windows select the project uv environment with its absolute `.venv/Scripts/python.exe` path. Use `SnakeBridge.Launch.artifact!("python", path)` in preparation. Bridge reads the environment's `pyvenv.cfg` and hashes the interpreter in its `home`. The guardian runs that interpreter directly with the child-only `__PYVENV_LAUNCHER__` set to the selected venv path. This is the [Windows Python 3.13 launcher protocol](https://github.com/python/cpython/blob/3.13/PC/venvlauncher.c). It preserves isolated imports without a second resident process. An execution agent needs the same real executable, hash, fixed environment including SystemRoot and absolute venv path in its approved profile. Protect the venv configuration and package tree along with the interpreter.

For Rust select `"rust"` and `RustExample.digest()`. `RustExample.square(ctx, 9)`
returns `{:ok, 81}`. The portable manifest binds the wrapper, exports, actual
executable bytes and complete Python SDK source inventory. The release directory
contains exactly `manifest.json`, `wrapper.ex` and `exports.json`. Its selected
pin is the SHA-256 of the exact deterministic manifest bytes. This pin is the
`deployment_sha256` used in the handshake; the export table hash remains
`release_id`. There is no copied driver artifact.

The manifest accepts exactly integer `schema: 1`; a floating value such as
`1.0`, an unknown field or a duplicate JSON key is invalid. Resolution checks
the manifest pin and grammar before acquisition or reading its artifact roles.

A local profile has exactly six keys: `language`, `digest`, `manifest`,
`manifest_sha256`, `exports`, and `binding: {:local, absolute_binding_path}`.
`profile/3` returns `{:ok, profile}` or a typed `Snakepit.Core.Error`.
`resolve/1` returns `{:ok, %{entries: entries, executable: program, env: env,
argv: argv, deployment: pin, release: exports_digest, language: language}}`.

The trusted binding lives at `releases/bindings/<pin>.json`, outside portable
identity. Its exact fields are `manifest_sha256`, `launcher`,
`environment_roots` and `pyvenv_cfg`. Python roots belong to the selected private
virtual environment; both SDK package roots and every relevant `.py` file are
verified, including missing or extra sources. `pyvenv_cfg` is a path/digest pair
and its one absolute home assignment is rechecked at launch. Rust uses empty
roots and null configuration. Relocation requires explicit preparation or
rebinding. Protect all inputs and dependency trees against mutation during
execution; verification does not defend against a malicious local administrator
or changes after verification. The inventory covers the two SDKs, not every
transitive foreign dependency.

Each invocation takes one positional input. The reviewed subset uses signed i64, lists of i64, Snakepit.Core.Value.Bytes and scoped buffer handles. Python sqrt returns a float. Rust encode returns text. The consumer uses owned Vec<u8> and Vec<i64> through generated Rust calls. Unsupported signatures, pointer ABIs, arbitrary attribute access and dynamic imports from callers are outside this profile.

One endpoint admits one normal call. A competing call returns :busy. Start another client with a distinct id for independent progress. Omitted ids are generated. Check status and error separately. An ordinary foreign exception completes with `foreign_error`, its actual message
bounded to 4096 UTF-8 bytes and Python type detail. A broken message hook falls
back to bounded text; arbitrary user exception text is not automatically secret
redacted. Invalid copied or retained output is completed execution with
`invalid_foreign_result`, invalid result validity and resource quarantine. It
cannot publish a handle or reopen the lane. Process-control exceptions and
malformed dispatch are not recoverable foreign errors. An unknown outcome after dispatch must never trigger automatic replay. Stop proof is separate from the operation outcome.

Use `SnakeBridge.Runtime.open_scope(ctx, "owner")` and put the returned scope
in the context for reviewed retain. Both default `:copy` and `:ref` permit an
explicit retain operation with that scope; `:strict_copy` refuses it. General
Python `:ref` can be configured before scope creation, but use requires a valid
scope. Direct Rust descriptor invocation is unsupported; generated Rust calls
submit the reviewed semantic reference through the installed authority catalog. The creating process may use size, Runtime.release and Runtime.close_scope. The endpoint holds the serial lane until the owner confirms a new scope or handle within the original deadline. Loss during publication retires the domain. Copied results need no confirmation. A client supports one live scope and up to 32 buffers. See integration/contracts/fixtures/live.exs for both languages. Do not send scoped contexts to another owner or reuse handles after release or session loss.

## Independent custody

Add `snakepit_sub_ind` and `sub_ind` as source dependencies alongside Direct. Configure the private namespace using [runtime configuration](../examples/config/runtime.exs) for local execution. For an agent, declare `:ssl` in the controller application's `extra_applications` and configure a verified SubInd client. The [example](../examples/custody.exs) shows both routes.

Pass `custody: %{provider: Snakepit.Sub.Independent, client: client, namespace: namespace, record: record, containment: scope}` to `SnakeBridge.Direct.start_link/1`. The namespace is a 16-byte ID. Give each active client an exclusive absolute record path on private persistent storage with one administrative writer. Choose the target scope, Linux `:group` or Windows `:strong`. Optional `lease_ms` defaults to 30,000 and accepts 3,000 through 300,000. The finite guardian deadline is 24 hours. Allow the entire remaining budget plus reserve_ms (default 500) inside the current joint grant. Insufficient lease refuses dispatch. Renewal can briefly occupy the serial lane.

For agent execution add `profile: name` to custody and use this exact profile:

```elixir
%{language: "python", digest: PyExample.digest(),
  manifest: "/controller/reviewed/manifest.json",
  manifest_sha256: target_manifest_pin,
  exports: "/controller/reviewed/exports.json",
  binding: {:remote, "/target/release/exports.json"}}
```

Transfer the target's manifest, matching wrapper and reviewed exports to the
controller during explicit preparation. The manifest describes the execution
target and may differ from the controller architecture. No controller
interpreter is selected or inspected for this route. The controller validates
its exact evidence; target preparation verifies its installation; the
authenticated agent authorizes its configured program, digest, environment,
argv, profile and containment. A missing configured route/profile or local
channel on a remote deployment is refused before acquisition.

Approve exactly `["-I", "-m", "snakebridge_guest.linked", target_exports, pin]`
for Python or `[pin]` for Rust. Use the manifest pin unchanged in both the agent
profile and host handshake. Python still validates selected foreign source
hashes. Native modules can differ across targets, so keep each generated API
paired with its target export table. Local binding evidence and controller
portable evidence do not replace authenticated remote authority.

After loss, fence the previous controller. Call `SnakeBridge.Direct.reclaim(custody)` with the original record, route and namespace. This inspects the original session, takes over at the observed epoch, reconciles START and requests cleanup. Only confirmed cleanup releases the record. Missing or ambiguous evidence keeps the slot unavailable. Resolve any pre-attachment reservation with the Sub operator. Never copy old handles to a fresh client, replay an uncertain operation or treat a recovered attachment as a result.
