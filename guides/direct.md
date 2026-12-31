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
executable bytes and complete private Python package inventory. The release directory
contains exactly `manifest.json`, `wrapper.ex` and `exports.json`. Its selected
pin is the SHA-256 of the exact deterministic manifest bytes. This pin is the
`deployment_sha256` used in the handshake; the export table hash remains
`release_id`. There is no copied driver artifact.

The manifest accepts exactly integer `schema: 2` and `"protocol": "pg3"`; a
floating value such as `2.0`, a prior protocol (`"pg2"` / `schema: 1`), an
unknown field or a duplicate JSON key is invalid. Resolution checks the manifest
pin, protocol identity and grammar before acquisition or reading its artifact
roles.

A local profile has exactly six keys: `language`, `digest`, `manifest`,
`manifest_sha256`, `exports`, and `binding: {:local, absolute_binding_path}`.
`profile/3` returns `{:ok, profile}` or a typed `Snakepit.Core.Error`.
`resolve/1` returns `{:ok, %{entries: entries, executable: program, env: env,
argv: argv, deployment: pin, release: exports_digest, language: language}}`.
Selection resolves this evidence immediately, so invalid inputs fail even if
no client is started. Each `Direct.start_link/1` resolves the selected profile
again before acquisition. Reusing a profile retains its pin, not a cached
verification of mutable installation files.

Use `Launch.profile/4` with an independently approved manifest digest as the fourth argument when the release selector alone is insufficient. Changing the local selector to another release then fails before launch. Keep approval, local bindings and release files protected for the lifetime of the process.

The trusted binding in `releases/bindings/<pin>.json` contains `manifest_sha256`, `launcher` and `pyvenv_cfg`. For Rust the configuration is null. For Python the configuration binds its path and digest. The author checks the selected isolated interpreter and requires one private site directory with both SDKs installed. The manifest records its relative path and the digest of every regular file, including extension libraries, wheel metadata, bytecode and transitive dependencies. Hosts verify the inventory before acquisition. Extra, missing and changed files require fresh preparation. The limits are 4,096 files, 256 MiB per file, 1 GiB total, 32 levels, 16,384 directory entries and a 1 MiB encoded manifest.

The Python guest starts in isolated mode, disables bytecode writes and skips automatic site initialization. A fixed bootstrap appends only the approved site directory to the base interpreter search path. Workloads depending on editable installs, .pth hooks or system packages must be packaged for that environment. Keep the interpreter, standard library, OS loader, dependent system libraries, directories and bindings under trusted administration. Installation verification cannot prevent concurrent filesystem mutation or constrain what trusted foreign code does after launch. Author discovery itself imports packages.

For a local deployment, the default channel is `:stdio`. On supported Linux x86-64 and AArch64 targets choose `channel: :local` for native Unix IPC. Pass `channel: {:local, absolute_relay_path}` for Windows named pipes or an explicit Linux relay. An agent deployment requires stdio. A failed channel never switches transports.

Generated calls accept their reviewed positional inputs and optional named arguments. The linked subset includes copied scalar values, signed integer lists, byte buffers and scoped handles. Rust accepts call-scoped text and byte views for supported signatures. Loader decisions and unreviewed native paths are never supplied by callers.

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

Install `snakepit_sub_ind` (which depends on `sub_ind_core`) and the consolidated `:sub` app (`apps/sub`). For local Independent, bind the approved `subd_ind` helper under `:sub` (`:independent_namespaces`) and construct the client with `SubInd.Local.client()`. Direct (`snakepit_sub`) is optional. Configure the private namespace using [runtime configuration](../examples/config/runtime.exs) for local execution. For a configured TLS agent, set `config :sub, native: false` (or `SUB_NATIVE_MODE=none`) and construct the verified client with `SubIndRemote.client/1`; it starts OTP `:ssl` and needs no local guardian or Rust. The [example](../examples/custody.exs) shows both routes.

Pass `custody: %{provider: Snakepit.Sub.Independent, client: client, namespace: namespace, record: record, containment: scope}` to `SnakeBridge.Direct.start_link/1`. The namespace is a 16-byte ID. Give each active client an exclusive absolute record path on private persistent storage with one administrative writer. Choose the target scope, Linux `:group` or Windows `:strong`.

Optional `lease_ms` defaults to 30,000 and accepts 3,000 through 300,000.
`reserve_ms` defaults to 500 and must be positive and smaller than `lease_ms`.
The finite guardian deadline is 24 hours. The remaining call budget plus
reserve must fit strictly inside the conservative joint grant. If it fits only
after refresh, admission renews and checks again; the refresh ceiling is the
earlier of the hard deadline and now plus the lease TTL. Otherwise dispatch
is refused with `:insufficient_lease`. Renewal occupies the same serial lane;
one invocation must fit a single grant.

The reserve is an engineering margin for elapsed time and scheduling delay.
Host and guest monotonic clocks can differ in rate or pause independently.
A timer becoming due is not the same as its owner processing it. Native custody
expiry and the guest execution lease provide separate enforcement: the guest
checks its lease before committing staged resource changes. A failed check skips
commit and attempts abort. A successful check is not an atomic commit deadline,
and effects already performed by the foreign function are not rolled back.
Noncooperative foreign code can keep running until native termination.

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

Take the exact `argv` from `SnakeBridge.Launch.resolve/1` for the prepared target. Python requires `-I -B -S -c`, the complete bootstrap string, the approved relative site directory, target exports path and pin. Rust receives just the pin. Reprepare and reapprove targets after a launch change. Use the manifest pin unchanged in both the agent
profile and host handshake. Python still validates selected foreign source
hashes. Native modules can differ across targets, so keep each generated API
paired with its target export table. Local binding evidence and controller
portable evidence do not replace authenticated remote authority.

After loss, fence the previous controller. Call `SnakeBridge.Direct.reclaim(custody)` with the original record, route and namespace. The adapter matches the saved identity and lease before taking any action. A live attachment requires takeover at the observed epoch and reconciliation of START. A settled session requires confirmed cleanup for its original scope. A definitive `never_started` removes only the matching unconfirmed intent and returns `cleanup: :not_started` with `containment_actual: nil`. It proves no process was acquired.

Use the [pinned Sub build](https://github.com/nshkrdotcom/snakepit#start-here) for both controller and agent. Use a fresh private namespace for a new installation. Keep original helpers and records for outstanding work. Missing records, unresolved reservations, denied inspection and mismatched identities require operator investigation. Never replay uncertain calls or reuse recovered foreign handles.

Cleanup confirmation applies to the selected scope. Linux process-group proof
does not cover descendants that escaped the group; root or guardian exit alone
does not prove group or Windows Job cleanup. Keep unresolved custody visible
even when the invocation result is already known.
