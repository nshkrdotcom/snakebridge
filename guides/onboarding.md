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

1. Run `mix snakebridge.bind markup.json --plan`. Inspect `public_api`, unsupported entries and blockers. Expect unescape to be callable and escape to lack type evidence. Check the selected operations are appropriate for your workload.
2. Substitute the approved top-level id in `mix snakebridge.bind markup.json out --expect-plan ID --prepare`. This generates source and prepares the local release. Plain bind without preparation only writes source.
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

## Type evidence

The observer checks selected modules in installed `name-stubs` directories, then adjacent stub files. It records source hashes and the partial marker. Live availability remains authoritative. A stub can supply a supported missing type, including a quoted simple name. It cannot add an absent callable. Positional order, keyword names, omissibility and parameter kinds must agree. The compiler rejects ambiguous overloads and unsupported declarations. It does not evaluate defaults or implement a Python type checker. For the underlying conventions see [Python typing distribution](https://typing.python.org/en/latest/spec/distributing.html) and [historical positional-only names](https://typing.python.org/en/latest/spec/historical.html).

## Which calls can be generated

The linked compiler builds a single ordered list of up to 64 named parameters. Call the Elixir function with a context followed by each required value. A zero-input function takes only the context. Supply reviewed optional arguments as a final binary-key map or list of pairs. Omission preserves the native default. Explicit nil requires a nullable rule. The Python guest uses the installed keyword placement, including required keyword-only arguments.

For Python the manifest's `types` entry lists required input domains in declaration order and the result last. For example, `"math.isclose": ["float", "float", "boolean"]` exposes `isclose(ctx, a, b)` with native default tolerances. For a true zero-input function supply just the result type. A hint cannot override contrary evidence. Input domains can select among disjoint stub overloads with the same calling convention. A return hint alone cannot resolve ambiguity. Open-ended positional and keyword tails are never forwarded.

A function that takes only optional keywords can expose a context-only call and an options call. For a function named sample.choose with a nullable integer limit, set "keywords" to {"sample.choose":{"limit":[0,100,null]}}. Omitting limit leaves the library default intact. Explicit nil passes None. Both the installed signature and any applicable stub must permit the reviewed values. Stubs can use the union operator or directly imported typing.Union and typing.Optional, including aliases. The observer retains unsupported branches and never evaluates a quoted annotation.

For Rust the source inventory preserves conditional declarations for explicit review and lists unresolved imports by public name where possible. An unconditional re-export may traverse private modules whose visibility varies when all declarations refer to the same source file. Review module conditions alongside the locked unit features. Only the actual target build checks availability and concrete call types. A unique declaration guarded by cfg requires an explicit conversion on its public route. Use owned for ordinary owned calls. A disabled call then fails the build without publishing that module. Conditional attributes that could change the declaration and conflicting variants remain blocked. It follows direct crate-local grouped re-exports and renamed free functions. It relates a reader argument to its implementation type parameter independent of the parameter's name. Direct functions may have zero or multiple parameters. Supported owned types are bool, i64, f64, String, Vec<u8> and Vec<i64>. Each may also be returned as Result<T, String>. The guest borrows &str and &[u8] arguments within the call. Multiple byte arguments use their own ranges in the same message. Mutable references, borrowed results and other error types remain outside direct generation. Unknown target conditions, glob imports, arbitrary alias chains, macros and unsupported specializations do not confer call authority. Review unresolved imports and compile selected calls together. Nightly and rustdoc JSON are unnecessary for the build.

Regenerate the wrapper, export table and guest as one reviewed unit when changing the compiler. Earlier tables with a distinguished first input are rejected.

## What an approved plan covers

The Python evidence includes the worker, observation runner, static reader, package initializer and term encoder, along with the actual interpreter hash. Changing them requires a fresh review, even when the generated names stay identical.

Rust preparation targets the rustc host in release mode. Use a normal dependency, including its Cargo alias where applicable. The compiler checks the selected binary and resolved library artifacts from Cargo, including cached units. A feature union from development dependencies can disagree with the actual release. Resolve that conflict in the author package or isolate the guest package. The command refuses to approve a mismatch. It rechecks source resolution after the build. Cargo configuration, build scripts and the local toolchain remain trusted.

### Reviewing conversions

Use full public call names under the manifest’s conversions key. A new member of a module receives no conversion permission from its neighbors. An unknown route or a rejected conversion blocks the plan.

- Python copy_bytes explicitly approves a bytes-to-bytes call whose resource behavior you have reviewed. A type hint alone cannot establish bounds. Use binary_reader for a callable accepting a binary stream and returning a context-managed binary reader. The guest reads at most 262145 bytes and rejects a result over 262144. Select deserialize_json for a byte parser requiring signed integer token checks.
- Rust reader requires a constructor that accepts the input slice and returns a reader over that slice. Use a reader_default object with a qualified type name only when a second default argument is intended. The emitted call checks the type, Default and Read against the selected build. The json conversion specializes each selected parser or serializer against the guest JSON value type.

The [example manifest](../examples/libraries.json) shows the selections and option bounds. Verify resource behavior independently before approving a new dependency.

### Image members

A pixel conversion is a closed set of roles on the selected decoder. See the Python stream opener and Rust dimensions method in the manifest. The selected methods must exist in the observed receiver inventory. The compiler emits inspection and crop operations with fixed input and output bounds. Configuration contains public identifiers and required features only. It cannot supply source, callbacks, or a different execution order.

For Python the opener must return an instance of the declared receiver. A crop returns a separately closeable receiver with a writable metadata dictionary. The guest checks instance state during execution and closes each receiver in a finally block. For Rust enable the optional pixels feature on snakebridge-guest. The locked build checks the field types, format constants, and callable methods. A successful build still needs the pixel oracle to verify the selected formats and channel meanings.

### What discovery proves

A Python stub describes the calls it accepts. The compiler checks the positional prefix and named arguments the guest will actually send. An unused live default can be absent from a stub. Every reachable overload must agree on the result and cover the reviewed options, including omission. A conflicting, opaque or variadic alternative can block a call. Check the review row before narrowing an input.

For Rust, explicit crate, self and super paths can chain through private modules. A public alias keeps its source location and defining name. A macro invocation appears as unresolved evidence because a source walk cannot see what it expands to. Glob imports and ambiguous dependencies can also leave gaps. Build the selected typed adapter against the locked consumer before relying on it.
