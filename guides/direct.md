# Generated Direct calls on Linux

Add `{:snakebridge_direct, path: "../snakebridge/apps/snakebridge_direct"}` to the host. Keep snakebridge, snakepit and sub as sibling checkouts. For a working consumer run the [contract commands](contract_development.md). In integration/contracts after preparation, use the generated API from the same VM throughout.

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

For Rust use language "rust", guest/target/release/reviewed-guest, generated/rust.json, RustExample.digest() and generated/rust.sha256. RustExample.square(ctx, [9], %{}) returns 81 in the completed outcome. The caller supplies an approved profile from trusted immutable storage. Hash checks cover the executable and export file. Keep the Python environment and its imported modules immutable too. A digest alone cannot establish trust.

Each invocation takes one positional input and empty keywords. The reviewed subset uses signed i64, lists of i64, Snakepit.Core.Value.Bytes and scoped buffer handles. Python sqrt returns a float. Rust encode returns text. The consumer uses owned Vec<u8> and Vec<i64> through generated Rust calls. Unsupported signatures, pointer ABIs, arbitrary attribute access and dynamic imports from callers are outside this profile.

One endpoint admits one normal call. A competing call returns :busy. Start another client with a distinct id for independent progress. Omitted ids are generated. Check status and error separately. A foreign exception can complete with an error. An unknown outcome after dispatch must never trigger automatic replay. Stop proof is separate from the operation outcome.

Use SnakeBridge.Runtime.open_scope(ctx, "owner") and put the returned scope and result_policy: :ref in the context for retain. The creating process may use size, Runtime.release and Runtime.close_scope. The endpoint holds the serial lane until the owner confirms a new scope or handle within the original deadline. Loss during publication retires the domain. Copied results need no confirmation. A client supports one live scope and up to 32 buffers. See integration/contracts/fixtures/live.exs for both languages. Do not send scoped contexts to another owner or reuse handles after release or session loss.
