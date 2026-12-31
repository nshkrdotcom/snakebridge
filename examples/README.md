# Call Python and Rust from Elixir

This unreleased foundation checkpoint retains native agent2 and Remote Direct production source. Complete adverse histories, experiments, cumulative saturation, native matrix joins and development qualification remain open. The selected 2.0.0 interfaces are source changes; these examples do not establish a qualified release.

From the SnakeBridge root on a prepared native Linux host, run both generated clients against Markdown, JSON, gzip and image libraries with the selected Mix and actual frozen tool receipt.

```sh
./examples/run_all.sh /absolute/selected/mix --tool-receipt /absolute/tools.json --command-output /absolute/fresh-example-evidence
```

The shell script enters the prepared examples project and replaces itself with the selected Mix `run --no-compile --no-start run.exs`. The runner verifies the frozen tools, generates clients and runs examples under original native command ownership. Install dependencies, build the observer and freeze both private Python environments before creating the receipt. The runner does not rebuild or modify those frozen tool environments. The observer and local relay reuse their owning repositories’ Cargo targets; the Markdown guest uses its own Rust project target. An explicitly configured signed development target takes precedence.

The locked Python SDK dependencies are installed as non-editable packages in
`examples/.venv`. Preparation binds every file in the private Python site directory. Editable installations are unsupported. Changes to SDK source invalidate the local wheel cache.

## Prerequisites

Keep `snakebridge`, `snakepit` and `sub` as sibling source checkouts. Required qualification tools are OTP 29.1.2, Elixir 1.20.5 built for OTP 29, Hex 2.8.0, Rust 1.98.0, Python 3.13, the approved TOML adapter, actual offline caches and the native Linux GNU or Windows MSVC toolchain. Prepare non-editable copied Python environments and real locks before freezing their receipt. The runtime and authoring environments have separate complete inventories.

From the prepared `examples` project, the explicit runner prefix is:

```sh
mix run --no-compile --no-start run.exs --tool-receipt /absolute/tools.json --command-output /absolute/fresh-example-evidence
```

Append `check` for actual selected-tool observations, or a selection below. Every execution needs a fresh evidence directory. Missing prerequisites, failed builds, unresolved original ownership or unconfirmed shutdown fail the run and preserve the original evidence.

On native Windows use the selected Mix in the approved signed development session. The canonical Sub development/signing entrypoints now require the actual base Python image/hash, all three native owner source hashes and retained native evidence directory. Supply those six fields exactly as documented in the transferred Sub `docs/signature-fixtures.md`; source or certificate availability is never inferred. Production release preparation uses the separate approved publisher/timestamp policy.

## Run one example

Append these arguments to the prepared runner prefix above. Dependencies and tool identities are prepared before this execution.

| Selection arguments | Guest and work |
|---|---|
| `python basic` | Python Markdown 3.10.2 renders one heading |
| `python concurrent` | Three Python guests each render two documents |
| `rust basic` | Rust pulldown-cmark 0.13.6 renders one heading |
| `rust concurrent` | Three Rust guests each render two documents |
| `python media` | orjson, gzip, Pillow and httpx |
| `rust media` | serde_json, flate2, image and regex |

## Use a prepared client

An application with a trusted executor can compile the generated Elixir source with only
`snakebridge_runtime` and `snakepit_core`. After preparation, run
`MIX_ENV=client mix compile --warnings-as-errors` and `mix deps.tree --only client`
inside this directory. On Windows set `$env:MIX_ENV = "client"` in a separate shell.
Deployment stays with the host. To launch a guest select `snakebridge` and
`snakepit_sub` as in [mix.exs](mix.exs). [render.ex](render.ex) shows acquisition,
readiness, reuse, and cleanup even on failure.

## Discover and review bindings

[The manifest](libraries.json) names packages, public Rust namespaces and conversion policies. [The generator](generate.exs) uses the same linked frontend as `mix snakebridge.bind`. Both default to preferred mode. A linked `preferred` subset conflicts with CLI `--full`. Exclusions apply in either mode. The runner compares the previous review by library, route and projection, including unsupported entries, unresolved imports, names, limits, identities, evidence, documentation and build resolution. It checks all requested plan pins before replacing any file. Individual replacements are atomic. An interrupted multi-file write still requires regeneration. For a named Rust collision, copy the full reviewed `public_api` into the entry and change both `name` and `outcome` for the conflicting route. CLI output puts wrappers in `lib/` and tables and Rust source in `native/<Module>/`. The runner stages those same bytes for its own Mix and Cargo builds. Review and seal each deployment separately.

The runner writes each inventory and review to `generated/python.review.json` or `generated/rust.review.json`. Inspect selected routes, unsupported reasons and the plan ID before approving a deployment. The runner accepts individual pins in `SNAKEBRIDGE_PYTHON_PLAN` and `SNAKEBRIDGE_RUST_PLAN`. A changed plan fails emission.

To review both languages as a single build after preparation, work from `examples`. The CLI and runner resolve `environment` and `cargo_target` from the manifest directory. An explicit `executable` replaces a selector. Combining selectors is rejected. On Linux the default tools live in `.venv/bin` and `../native/target/debug`. Windows uses `.venv/Scripts` and the signed Cargo target’s `debug` directory.

```sh
mix snakebridge.bind libraries.json --full --plan --tool-receipt /absolute/tools.json --command-output /absolute/fresh-command-evidence
mix snakebridge.bind libraries.json new_output --full --expect-plan "$REVIEWED_ID" --tool-receipt /absolute/tools.json --command-output /absolute/fresh-command-evidence
```

Use the combined plan’s `id` for `REVIEWED_ID`. The destination must be new. It receives Elixir modules, native export tables, the Rust guest entry point and an inventory. Compilation and sealing remain separate. A pin checks drift. Only run observation on trusted packages and tools.

| Library | Generated calls exercised by the runner |
|---|---|
| orjson | `loads` and `dumps` exchange bytes and nested JSON values. The installed stub supplies type alternatives. The manifest narrows `Any` to JSON with string keys, finite numbers and signed 64-bit integers. |
| gzip | The compression policy projects an observed compressor and opens an in-memory reader for `decompress`. A read beyond 256 KiB completes with a foreign error. Raw one-shot decompression has no approved projection. |
| Pillow and io | Open a BytesIO stream, inspect size and mode, crop, save to another stream, check channel bytes and close the objects. |
| httpx | Build identical offline requests and read Request.extensions. Omission inherits 4.5 seconds and explicit nil disables all four timeouts. Verify close and stale use. |
| serde_json | from_slice and from_str return structured data. Both reject signed integer overflow even under duplicate keys. to_string and to_vec serialize it. |
| flate2 | Write and finish gzip, zlib and deflate encoders. Verify stale handles through actual outcome calls. Bound each decoder to 256 KiB and cross-check with Erlang zlib. |
| image | Guess format, inspect dimensions, decode under limits, crop and encode PNG through an enum-selected writer. |
| regex | Construct a regex, match and reject inputs, and observe a construction error. |

```elixir
alias Snakepit.Core.Value.Bytes
{:ok, %Bytes{data: archive}} = PythonExamples.compress(ctx, %Bytes{data: <<0, 255>>})
<<0, 255>> = :zlib.gunzip(archive)
{:ok, 4} = PythonExamples.getmodebands(ctx, "RGBA")
```

The manifest’s `keywords` entries narrow optional parameters on discovered functions. A two-integer range permits values within those bounds. Appending null also permits explicit nil. A named constant selects its exact observed integer. For example, `dumps(ctx, data, %{"option" => 1})` uses the locked version’s `OPT_INDENT_2`.

Call `compress(ctx, bytes)` or `compress(ctx, bytes, %{"compresslevel" => 1, "mtime" => nil})`. The guest passes data positionally, sends only supplied keywords and preserves explicit Python None. The example uses the reviewed bounded reader for gzip.

The application checks its input envelope before opening streams. The example accepts uncompressed bottom-up 24-bit BMP with a 54-byte header and padded rows, or noninterlaced 8-bit RGB/RGBA PNG with IHDR, IDAT and IEND only. Encoded inputs are limited to 1 MiB, each axis to 4096 and each surface to 4,194,304 pixels. The crop must fit the source. The Rust decoder additionally receives a limits record with an allocation setting capped at 16 MiB. These checks do not bound library scratch space or execution time. Callers composing raw generated methods must enforce their own image policy.

The runner independently inflates the encoded 1×1 PNG and checks the pixel including alpha. It exercises bad envelopes, invalid crop rectangles, a rejected output format, and guest errors followed by reuse. See [the actual sequence](render.ex).

Use the generated `*_outcome` function for the original receipt. See the [compiler scope](../core/snakebridge_compiler/README.md#linked-discovery) for limits.

## Read the output

The examples run in order. Each **Basic** example starts one guest and makes one call.

```text
Python Markdown / Basic · 1 guest · 1 call
  # Hello, **Elixir**! → <h1>Hello, <strong>Elixir</strong>!</h1>
```

Each **Concurrent** example starts three Elixir tasks, each with its own guest. Rows are grouped by Direct client ID. Call 2 uses the same guest as call 1. Compare the first calls across guests to see how they overlap.

Start and end times are microseconds from the first call, measured around the generated Elixir API. Peak overlap counts calls in flight, including time waiting for replies. It can vary between runs. A full run checks 14 Markdown results plus the upstream calls and prints six PASS lines after confirmed Linux process-group or Windows Job cleanup.

## Follow a call

[Generation](generate.exs) selects Python’s `markdown.markdown` and a [typed Rust function](rust/src/lib.rs) that passes the parser to `html::push_html`. The generated Elixir modules expose `PythonExamples.render(ctx, text)` and `RustExamples.render(ctx, text)`. Each returns `{:ok, html}` or `{:error, %SnakeBridge.Error{}}`. For the full receipt call `render_outcome/2` instead.

[The examples](render.exs) start real external guests through SnakeBridge Direct, Snakepit and linked Sub on the original host by default. Each client owns one serial lane. The concurrent example waits for three clients to become ready, then gives each Elixir task its own context. Each task reuses that guest for its second call. The owner stops each client in an `after` block. Keep the original BEAM running throughout.

Use trusted local source and build outputs. The examples run the code you just built. Keep target artifacts and their dependency closure immutable during a run. For the broader fault and resource checks, see [consumer acceptance](../guides/contract_development.md).

## Independent custody

Run the prepared runner prefix plus `independent /absolute/path/to/config.json` in the same build environment. The runner selects the build before startup. Local placement uses MIX_ENV=independent with `SubInd.Local`, agent placement uses MIX_ENV=agent (`config :sub, native: false`) with `SubIndRemote` and OTP SSL (zero local native binaries or Rust required), and MIX_ENV=both combines Direct (`Sub`) and local Independent (`SubInd.Local`) from the single `apps/sub` (`:sub`) package. The example runner builds guests and needs native authoring tools. A deployed agent controller needs only the BEAM client and approved deployment material. All six cases still call the same generated operations. A failed route or missing credential fails the run.

On Linux keep the full namespace path plus `/<32-hex-session-id>/socket` below 108 bytes. For local custody, provision a private, persistent directory for exclusive controller records and a separate empty private namespace named with 32 lowercase hex digits. Use mode 0700 on Linux and an owner-only ACL on Windows. Create a separate private audit directory. Use normalized absolute paths outside your checkout. From examples, compile the selected local build first (for example, `MIX_ENV=independent mix compile`). Verify the helper under `_build/independent/lib/sub/priv/native` against the approved installation and record its SHA-256 and package version from `priv/installed-subd_ind.json`. Replace the placeholder below. Combined runs must match the same approval or use a separate namespace.

```json
{"route":"local","namespace":"/private/0123456789abcdef0123456789abcdef","records":"/private/records","audit_dir":"/private/audit","package_version":"0.1.0","sha256":"<64 lowercase hex digits>"}
```

Each slot retains sensitive launch intent until cleanup is confirmed. Keep the namespace and journal together across controller restarts. Do not delete a record to make a retry succeed. See [reclamation](../guides/direct.md#independent-custody).

For remote execution, first prepare each target with its native tools and run its local examples. Provision [Sub's native agent](https://github.com/nshkrdotcom/sub/blob/main/docs/maintenance.md#native-agent) with a private namespace and audit directory, the verified guardian, one authorized client leaf and two fixed profiles. The agent uses the deployed interpreter and Rust executable. It needs no BEAM. Keep TLS keys outside the repository. The controller needs the exact same reviewed export files.

| Field in the agent configuration for this runner | Value |
|---|---|
| `route`, `host` | `"agent"` and the configured route name |
| `address`, `port` | Numeric control-listener network address and integer port |
| `data_address`, `data_port` | Independently configured numeric data-listener network address and integer port |
| `server_name` | Certificate identity verified independently of both network routes |
| `certfile`, `keyfile`, `cacertfile` | Absolute paths to the controller certificate, key and trusted server CA |
| `namespace`, `records`, `containment` | Namespace hex ID, private controller record directory and target `"group"` or `"strong"` |
| `profiles` | Object mapping `python` and `rust` to the SHA-256 of each exact agent profile file |
| `guests` | Object with those same keys, each containing `manifest` (controller path to the target manifest), `manifest_sha256` (trusted target pin), and `exports` (absolute target export path) |

Pin the exact argument lists from [the launch contract](../guides/direct.md#independent-custody). Start the agent on the execution host with the absolute host configuration path. Supply the controller configuration to the same Independent command. The runner prints the selected host and checks returned HTML and cleanup. Never ship the agent's private key to the controller.

Transfer the target manifest and its matching `wrapper.ex` and `exports.json`
together to the controller. Generate the API from those target exports. The
agent profile must approve the exact argv containing that manifest pin. Rebuild
and reseal target artifacts after changing either SDK, wrapper or executable.

Run the prepared runner prefix plus `both CONFIG` with a local Independent configuration for a simultaneous VM-bound and Independent deployment. This composition explicitly selects both adapters and uses the same generated function on each. Provision a separate owner-private namespace directory before starting the local route.

### Direct local guest traffic

Use the prepared runner prefix plus **local** for both languages, or the same prefix plus **local independent CONFIG** with a local Independent configuration. Linux uses native OTP Unix sockets with kernel peer credentials. Windows builds the named-pipe relay. For an explicit relay on Linux, pass `channel: {:local, absolute_helper_path}` to Direct. Both channels use the same reviewed exports and serial request semantics. The local channel closes guest stdin after authentication bootstrap. A channel failure ends that client. Remote agents use stdio.

### Compressed input boundaries

Python decompress and Rust multi_gz_decoder_new process concatenated gzip members and reject trailing non-member text. The Python reader accepts an empty stream and gzip zero padding. Rust gz_decoder_new returns the first member and ignores further bytes. The Rust Deflate and zlib constructors read one stream. Use the single-stream calls only when ignoring trailing data is acceptable. The reader ceiling is 262,144 output bytes across the call. Malformed gzip, a truncated checksum or excess output produces a completed error. The example exercises the same guest again at the exact ceiling.
