# Add a library

Use a trusted development machine with the [source prerequisites](../README.md#run-the-examples). Planning imports Python code. Preparation builds trusted Cargo dependencies and records local executable and environment hashes. Neither action happens during client application startup.

## Python in one manifest

Run the Python basic example once to prepare the interpreter and both guest packages. Work from the Bridge `examples` directory in the default Mix environment. Save this as `markup.json`.

```json
[{"language":"python","profile":"linked","environment":".venv",
  "module":"Markup","modules":["html"],"runtime_observation":true,
  "types":{"html.unescape":["string","string"]}}]
```

`modules` limits discovery. The observer finds the function and its calling convention. Python's unannotated unescape needs the string domain supplied here. A hint cannot create a missing function. When adding a third-party package, include it in your locked environment before observing.

1. Run `mix snakebridge.bind markup.json --plan --tool-receipt /absolute/tools.json --command-output /absolute/fresh-command-evidence`. Inspect `public_api`, unsupported entries and blockers. Expect unescape to be callable and escape to lack type evidence. Check the selected operations are appropriate for your workload.
2. Substitute the approved top-level id in `mix snakebridge.bind markup.json out --expect-plan ID --prepare --tool-receipt /absolute/tools.json --command-output /absolute/fresh-command-evidence`. This generates source and prepares the local release. Plain bind without preparation only writes source.
3. Save the following as `call.exs`. Run `MIX_ENV=prod mix run call.exs`. In signed Windows PowerShell set `$env:MIX_ENV='prod'` for that command and remove the variable before planning again. The examples project includes the local custody adapter in prod and the observer in dev.

```elixir
Code.compile_file("out/lib/markup.ex")
{:ok, profile} = SnakeBridge.Launch.profile("out.releases/Markup", "python", Markup.digest())
{:ok, pid} = SnakeBridge.Direct.start_link(profile: profile, custody: %{provider: Snakepit.Sub.Binding})
try do
  :ok = SnakeBridge.Direct.await_ready(pid, 10_000)
  {:ok, ctx} = SnakeBridge.Direct.context(pid)
  {:ok, "<A>"} = Markup.unescape(ctx, "&lt;A&gt;")
after
  {:ok, %{cleanup: {:confirmed, _}}} = SnakeBridge.Direct.stop(pid)
end
```

In an application compile only `out/lib` with the client runtime. The host supplies the running context. Keep local bindings private. A controller must retain responsibility for any unconfirmed stop.

## Rust from a locked Cargo package

Use the same two Mix commands with this manifest instead. Build the observer first with `cargo build --locked --manifest-path ../native/Cargo.toml -p snakebridge-rust-observer`.

```json
[{"language":"rust","profile":"linked","module":"Probability",
  "cargo_target":"../native/target","manifest":"Cargo.toml",
  "modules":["statrs::function::erf"]}]
```

Use a dedicated Cargo package. The paths below assume its manifest is beside the input JSON in examples. Generate and review its lockfile before planning.

```toml
[package]
name = "probability_client"
version = "0.1.0"
edition = "2021"
[[bin]]
name = "probability"
path = "out/native/Probability/main.rs"
[dependencies]
statrs = {version = "=0.18.0", default-features = false}
snakebridge-guest = {path = "../native/crates/guest"}
snakepit-guest = {path = "../../snakepit/native/crates/guest"}
```

The observer finds erf, erfc and both inverses without a function list. Preparation selects the binary by its generated source path, builds the locked host release and reads the reported executable from Cargo. Use `out/lib/probability.ex`, `out.releases/Probability`, language `rust` and `Probability.digest()` in the same client code. Check `{:ok, n} = Probability.erf(ctx, 1.0)` against `:math.erf(1.0)` within 1e-10.

## Repeat or change the build

- Both entries can share one array and output directory. Use one approved plan. Releases publish per module. If a build fails, check the command outcome before using any module.
- Repeat preparation with the same pin and untouched output. The task checks the generated file set and contents on retry and after compilation. Keep extra files out of that directory.
- For a changed input use a fresh destination, adjust the Rust bin path to match and review again. An old pin cannot approve new evidence. A failed compile can leave verified source ready for retry.
- A missing executable calls for checking the environment directory or observer build. An invalid custody error calls for checking that the selected host includes the adapter. A plan with omissions calls for reviewing the available type evidence and supported conversions.
- The local workflow assumes a controlled project, interpreter, toolchain, dependency cache and target directory. A plan pin does not authenticate all build inputs. Keep production approval and installation policy separate.

## Type evidence and selection

Prepare the locked observer environment separately from the application. The examples runner does this with uv. For Python, static Griffe evidence and typeshed or adjacent stubs inform selection. The checker probes eligible declared calls and stubtest compares applicable stubs with the installed runtime. Runtime observation requires explicit approval because imports execute package code. Read eligibility and loss reasons before accepting a route. A missing checker or failed analysis stops authoring. A result of Any leaves the type unverified. A conflicting concrete type or unresolved set of overloads blocks selection.

For Rust, build the observer against the locked Cargo package. It consumes rustdoc JSON with the selected features and target. Stable authoring uses RUSTC_BOOTSTRAP in the documentation subprocess for the unstable JSON output. Only the selected locked build verifies a concrete call. Review explicit type arguments, resource ownership and public routes even when aliases point to one definition.

### Reviewing conversions

Start with the [working manifest](../examples/libraries.json). Every policy is attached to its public route.

- Python types lists required inputs in order and the result last. Declare classes in receivers and resources, specify a finalizer where needed, and mark consuming methods in consume. Omitted keywords run library defaults. Explicit nil passes None only where nullable.
- Select json_documents for a text or byte parser that must preserve signed integer admission before parsing. Unmarked bytes remain opaque.
- Python bounded_read requires a binary context manager opened with fileobj and mode. Rust read_limit requires an implementation of std::io::Read. Both read one byte past the declared ceiling to distinguish overflow from exact completion.
- Rust monomorphize selects concrete arguments. A configure projection builds a default record, sets reviewed optional unsigned fields within bounds and applies a receiver method before consuming it. A writer projection captures output through a byte cursor and permits only the declared enum variants.

Review [the supported matrix](../core/snakebridge_compiler/README.md#linked-discovery) before exposing a new projection. Regenerate, build and seal the client and guest together. Qualify malformed data, resource release and the next call on the same guest.
