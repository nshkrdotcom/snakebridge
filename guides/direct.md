# Generated calls

Install snakebridge and snakepit_sub for VM-bound clients. For Independent clients select snakepit_sub_ind instead. Both can be present. Use [the contract consumer](contract_development.md) to prepare a trusted target and keep its pin and directory protected together.

```elixir
profile = SnakeBridge.Launch.profile!("generated/releases", "python", PyExample.digest())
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

Use a pinned worker with or without pooling. Add snakepit_pool to schedule ready members. See [the full consumer](../integration/contracts/full.exs). Schedulers never own a guest or its live handles. For registered targets, add snakepit_runtime and select the resolver explicitly.

On Windows use the prepared paths in `integration/contracts/paths.exs` and expect `:strong` Job evidence.

```elixir
profile = %{
  language: "python",
  executable: Path.expand("../../.venv/bin/python"),
  exports: Path.expand("generated/python.json"),
  digest: PyExample.digest(),
  artifact: File.read!("generated/python.sha256")
}
{:ok, pid} = SnakeBridge.Direct.start_link(id: "math", profile: profile)
:ok = SnakeBridge.Direct.await_ready(pid, 10_000)
{:ok, ctx} = SnakeBridge.Direct.context(pid)
%{status: :completed, value: 3.0} = PyExample.sqrt(ctx, [9], %{})
{:ok, %{cleanup: {:confirmed, :group}}} = SnakeBridge.Direct.stop(pid)
```

On Windows select the project uv environment with its absolute `.venv/Scripts/python.exe` path. Use `SnakeBridge.Launch.artifact!("python", path)` in preparation. Bridge reads the environment's `pyvenv.cfg` and hashes the interpreter in its `home`. The guardian runs that interpreter directly with the child-only `__PYVENV_LAUNCHER__` set to the selected venv path. This is the [Windows Python 3.13 launcher protocol](https://github.com/python/cpython/blob/3.13/PC/venvlauncher.c). It preserves isolated imports without a second resident process. An execution agent needs the same real executable, hash, fixed environment including SystemRoot and absolute venv path in its approved profile. Protect the venv configuration and package tree along with the interpreter.

For Rust select "rust" and RustExample.digest(). RustExample.square(ctx, 9) returns {:ok, 81}. The manifest binds the wrapper, exports, driver, selected executable and Python SDK files to a prepared host. Protect all inputs and dependency trees. Mutable paths require verification on every launch and a trusted writer during execution.

Each invocation takes one positional input. The reviewed subset uses signed i64, lists of i64, Snakepit.Core.Value.Bytes and scoped buffer handles. Python sqrt returns a float. Rust encode returns text. The consumer uses owned Vec<u8> and Vec<i64> through generated Rust calls. Unsupported signatures, pointer ABIs, arbitrary attribute access and dynamic imports from callers are outside this profile.

One endpoint admits one normal call. A competing call returns :busy. Start another client with a distinct id for independent progress. Omitted ids are generated. Check status and error separately. A foreign exception can complete with an error. An unknown outcome after dispatch must never trigger automatic replay. Stop proof is separate from the operation outcome.

Use SnakeBridge.Runtime.open_scope(ctx, "owner") and put the returned scope and result_policy: :ref in the context for retain. The creating process may use size, Runtime.release and Runtime.close_scope. The endpoint holds the serial lane until the owner confirms a new scope or handle within the original deadline. Loss during publication retires the domain. Copied results need no confirmation. A client supports one live scope and up to 32 buffers. See integration/contracts/fixtures/live.exs for both languages. Do not send scoped contexts to another owner or reuse handles after release or session loss.

## Independent custody

Add `snakepit_sub_ind` and `sub_ind` as source dependencies alongside Direct. Configure the private namespace using [runtime configuration](../examples/config/runtime.exs) for local execution. For an agent, declare `:ssl` in the controller application's `extra_applications` and configure a verified SubInd client. The [example](../examples/custody.exs) shows both routes.

Pass `custody: %{provider: Snakepit.Sub.Independent, client: client, namespace: namespace, record: record, containment: scope}` to `SnakeBridge.Direct.start_link/1`. The namespace is a 16-byte ID. Give each active client an exclusive absolute record path on private persistent storage with one administrative writer. Choose the target scope, Linux `:group` or Windows `:strong`. Optional `lease_ms` defaults to 30,000 and accepts 3,000 through 300,000. The finite guardian deadline is 24 hours. Allow the entire remaining budget plus reserve_ms (default 500) inside the current joint grant. Insufficient lease refuses dispatch. Renewal can briefly occupy the serial lane.

For agent execution add `profile: name` to custody. Replace `executable` in the deployment with `agent_exports`, the target export path. Keep `exports` pointing to the controller copy of that exact reviewed file. Native Python modules can have different source hashes per target. Use the matching generated module and export table. Pin the interpreter environment, imported code, guest executable, working directory, environment and containment on the execution host.

The deployment ID is lowercase SHA-256 of the language name, one zero byte, the 64-character lowercase export digest and the 64-character lowercase executable digest concatenated in that order. Allow only `["-I", "-m", "snakebridge_guest.linked", agent_exports, deployment_id]` for Python or `[deployment_id]` for Rust. The [launcher](../apps/snakebridge/lib/snake_bridge/launch.ex) validates the local table and constructs the arguments. The native agent checks its pinned profile.

After loss, fence the previous controller. Call `SnakeBridge.Direct.reclaim(custody)` with the original record, route and namespace. This inspects the original session, takes over at the observed epoch, reconciles START and requests cleanup. Only confirmed cleanup releases the record. Missing or ambiguous evidence keeps the slot unavailable. Resolve any pre-attachment reservation with the Sub operator. Never copy old handles to a fresh client, replay an uncertain operation or treat a recovered attachment as a result.
