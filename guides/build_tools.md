# Explicit observation and generation tools

These commands run from `tools/snakebridge_observer` in a source checkout, or the installed flat product root. The observer is an explicit effect shell around the [pure compiler](binding_compiler.md). It starts no runtime topology.

## Explicit build workflow

Ordinary `mix compile` compiles existing Elixir source only. There is no custom
compiler hook. Runtime observation is an explicit subprocess operation:

```sh
cd priv/python
python3 -m snakebridge_observe \
  --module math --symbol sqrt --format etf --output ../../observations.etf
cd ../..
```

The observer imports only the selected module and looks up selected paths. It
does not recursively discover packages. Import execution is isolated and bounded
by time and combined stdout/stderr limits. The included runner contains descendants with POSIX
process groups and `waitid`/`WNOWAIT`, or a native Windows Job. It is not a
security sandbox. Worker stdout is reserved for protocol output; Python and
native writes from imported code are captured as bounded diagnostic stderr. It does not
evaluate forward annotations or stringify opaque defaults. Runtime signatures,
descriptor binding, explicit `None`, unknown shapes and raw docs survive into
the observation. Stub acquisition remains an additional explicit observation
tool; the pure compiler already retains supplied alternatives and provenance.

The observation root includes `snakebridge.environment/1` evidence: Python
version and implementation, implementation cache tag, platform and SOABI,
observer version/content digest, and selected or already loaded defining
module content digests. Paths are used locally to select bytes and are never
portable identities. Files are read only inside the bounded observer child,
at most 16 MiB each and 64 MiB in total; missing, changing, unreadable, symlinked,
built-in and larger origins have an explicit unknown digest. No additional
modules or distributions are searched to fill those gaps.

Supply `--manifest-sha256 HEX_DIGEST` to record a reviewed lock or environment
manifest identity. The observer treats it as operator evidence; it does not
install packages or verify the claimed manifest. Stub acquisition remains
`not_observed`. These fields document the observed environment and do not prove
that a later runtime matches it. The host evaluates deployment compatibility independently; observation provenance is not a hardcoded execution condition.

Write a JSON selection such as:

```json
[{"module":"Example.Math","name":"sqrt","identity":["math","sqrt"]}]
```

Convert it without executing Elixir and generate a new output directory:

```sh
cd priv/python
python3 -m snakebridge_observe.etf selection.json selection.etf
mix snakebridge.generate observations.etf selection.etf generated_math ExampleMath
mix snakebridge.check generated_math observations.etf selection.etf
```

The build shell decodes bounded uncompressed ETF with `:safe`, validates it and
writes only a new destination. The manifest is committed last. A failed writer
removes its private stage. The complete nonempty directory is published by
same-parent rename; an existing destination, including a dangling symlink, is
refused. Concurrent cooperating publishers yield one complete generation and
one normalized destination-exists error. Missing parent directories are made
explicitly. No successful empty publication is accepted. There is no
implicit current pointer, stale-file cleanup or stale lock recovery problem.
Configure an ordinary consumer's `elixirc_paths` to include one verified,
immutable generation. Switching generations is an explicit build choice.

The manifest retains environment evidence and hashes the entire observation,
including that evidence, plus the selection. The three-argument check compares
these supplied inputs with the recorded hashes, so changed environment evidence
invalidates the generation context even when the emitted source would be the
same. `mix snakebridge.check generated_math` checks stored file integrity only;
it does not reobserve Python or attest runtime compatibility.

## Build identity and compatibility

`SnakeBridge.Build.generate/4` requires explicit `namespace` and `reserved_modules` (an empty inventory is explicit), with optional `missing_policy` and `stub_only_policy`. The immutable `snakebridge.generation/2` manifest includes compiler semantic identity, ABI, versioned canonical plan encoding and hash, aggregate interface hash, options hash, observation/selection hashes, generation ID, namespace, evidence, and artifact hashes. The generation ID tracks the canonical plan independently of per-operation `operation_id` and `interface_id` contracts, so renaming a wrapper or adding an unrelated export leaves existing operation contracts intact. Generated modules record `__snakebridge_generation__/0` and ABI 2 while emitted descriptors carry only their own operation and interface IDs. `verify_reproducibility/4` replans and compares recorded identity and emitted file hashes without importing Python. Diagnostic-stub emission, richer acquisition profiles, exhaustive discovery and CLI ergonomics are subsequent implementation work. No generated source embeds host-specific paths or mandates the observation interpreter.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.

## Portable deployment preparation

`SnakeBridge.Observer.Linked.seal/5` takes language, selected absolute launcher,
verified actual executable digest, wrapper file and export table. It creates a
canonical manifest with sorted map keys and exactly `exports.json` and
`wrapper.ex` file roles. Python evidence includes every `.py` source file under
both installed SDK package roots, named relative to `snakebridge_guest` and
`snakepit_guest`; Rust has an empty environment inventory. The redundant driver
copy is absent. Source and dependency locks remain ordinary build evidence.

The manifest hash selects an immutable release directory. Preparation verifies
the selected installation and writes a separate trusted local binding before
updating the language pin. Equivalent installed contents at different roots
have the same portable pin. Local paths and `pyvenv.cfg` bytes belong only to
the binding. Runtime needs neither Observer nor Compiler and performs no
package import to discover an installation. See [launch](direct.md).
