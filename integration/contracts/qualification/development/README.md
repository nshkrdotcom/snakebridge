# Exposed development FFI corpus

This source-owned cycle contains **12 independent Python upstream packages and
13 independent Rust upstream crates**, each with one selection-only positive,
one declared positive and one typed pre-effect negative. It is development
material. These families are exposed and must be excluded from every subsequent
blind holdout. Neither generating a manifest nor executing a direct native
oracle passes the generated-binding comparison.

`catalog.json` supplies actual selections, reviewed declarations and public
`*_outcome` scenarios. The independent programs in
`../../fixtures/development/python_oracle.py` and
`../../fixtures/development/rust/src/main.rs` call upstream APIs directly and
compute their values at execution time. They do not import Bridge/Pit, read the
catalog, or copy expected answers from generated output. The Python version
table and Rust exact dependency versions are part of the cycle's source freeze.

| Language | Independent upstream families | Main distinctions |
|---|---|---|
| Python | packaging, idna, click, pyhumps, wcwidth, webcolors, httpx, Pillow, PyYAML, parso, charset-normalizer, Pygments | Scalars, bytes, nested maps/lists, aliases/re-exports, optional keyword omission, class methods, actual extension-backed image resource, HTTP response construction/read/close |
| Rust | deunicode, shell-words, textwrap, escape8259, pluralizer, base91, unicode-normalization, enquote, stringcase, glob, voca_rs, unescaper, adler2 | Scalars, copied bytes/vectors, fallible parsing, modules, mutable process-local rule state, constructors/borrowed methods, owned resource retirement, a no-default-features dependency |

The Rust APIs/versions come from the immutable exposed R34 and earlier adler2
research. Python API signatures/versions were inspected in the provided runtime's
actual package source. Those inspections are source evidence, not executions on
the required Python 3.13/native Windows cells. In particular the Pillow oracle
requires its real CPython extension; it does not substitute a pure implementation.

## Native prerequisites and exact preparation

Use native Linux GNU and native Windows MSVC, never a Windows result from WSL.
Prepare CPython 3.13, the selected Elixir/OTP and Rust toolchains, the actual Rust
observer, approved package inputs and the verified DIST-C05 extracted-package
capsule/results. Each named upstream must already be installed in the selected
Python environment or present in the approved offline Cargo cache. There is no
network install in this producer. Source archives must be the same bytes on both
hosts (use the common Python source archive for platform-specific wheels).

Review the actual package licenses and retain that review as a pinned local file.
Preparation reads package/version/license from each real source archive, verifies
every supplied archive SHA-256 and binds Rust archives to the real Cargo.lock
checksum. It does not invent registry checksums or infer a license from a project
name. The host's installed Python environment and package build provenance are
separately pinned by the actual `snakebridge.ffi.tools/1` receipt produced by
`mix snakebridge.qualify tools --manifest ABS_TOOLS_INPUT --out ABS_TOOLS_RECEIPT`.
Its complete private environment inventory includes importable bytecode and all
other regular files, with no checkout/cache exclusions. Provision that final
environment before capturing it. Native and generated calls disable bytecode
writes and reverify the entire inventory before and after each case. A matching
version string alone is not a claim that an installed tree is identical to an
archive. Captured tools and the observer are also pinned by actual bytes.

From `integration/contracts/fixtures/development/rust`, generate the exact missing
mechanical lock with the approved Rust 1.98 offline registry cache:

```sh
cargo generate-lockfile --offline --manifest-path Cargo.toml
cargo metadata --frozen --offline --format-version 1 --manifest-path Cargo.toml
```

Inspect the resulting package sources/checksums against the approved archives.
No unpublished SDK is required by this independent oracle project. If a package
cannot be resolved, retain the failure and provide its exact approved cache input;
never change versions or features to manufacture a passing old cycle. A source
correction starts a new exposed development cycle.

The finite preparation configuration has exactly:

* `schema`: `snakebridge.ffi.development-inputs/1`.
* `host_inputs`: the actual `Batch.host!/1` object from the FFI runner: `host_id`,
  `target`, absolute `cargo`, `elixir`, `mix`, `python`, `rustc`, `rust_observer`,
  `python_environment`, and the exact `principal` object. Optional source/frozen
  inputs and Windows signing fields follow that existing host schema.
* `packages`: one key for every `language/family` in `catalog.json`, each an exact
  `{path, sha256}` commitment to a real approved `.crate` or Python source archive.
* `package_artifacts`, `package_results`, `license_review`: each an exact
  `{path, sha256}` commitment. Package results must be actual `executed_passed`
  DIST-C05 results bound to the supplied artifacts manifest.
* `toolchain`: an exact `{path, sha256}` commitment to that native host's actual
  complete-environment `snakebridge.ffi.tools/1` receipt. Its host, target,
  host_id, five executable hashes, observer and environment must match
  `host_inputs`; a configuration string cannot manufacture a tool observation.

No example fake path, hash, receipt or positive output is installed. The local
engineering agent populates these mechanical host facts from provisioned inputs.
All output directories are fresh, outside the repositories. On each native host:

```sh
python3.13 -I qualification/development/prepare.py prepare --configuration ABS_HOST_INPUTS --output ABS_FRESH_NATIVE_OUTPUT
```

The command builds the independent Rust program with `--frozen --offline` and the
actual target, executes all 75 native oracle cases, captures bounded stdout and
stderr separately and retains each command, exit observation and actual value.
Failed/interrupted output remains evidence; do not reuse its directory. Root exit
does not imply descendant cessation. Native receipts with shared schema field
names `pre_reveal_*` are explicitly `development: true`; they are **not** blind
pre-reveal approvals and contain no fabricated freeze/selector identity.

Command acquisition uses the original absolute end. A durable intent names the
original creator PID, one attempt identity, executable pin and end before create
is scheduled. OS create may block its loop thread: no instantaneous cancellation
or universally bounded create is claimed. Timeout/cancel records a distinct
pending obligation, retains the same owner through repeated cancellation, and
uses any late child only for cleanup. The final failed receipt cannot overwrite
the original intent/pending records. An indefinitely pending creation leaves the
outer coordinator failed with that named obligation. Output-I/O failures also
retain ownership; actual child PID/exit facts are printed on the bounded parent
diagnostic channel if final receipt writing fails. Executable bytes are checked
before launch and again afterward.

Every input/output route rejects `..`, links and reparse ancestors before first
mutation. Archive metadata reads support bounded ordinary non-ZIP64 ZIP and
USTAR/PAX/GNU-long-name TAR, optionally gzip-compressed. ZIP directory counts,
aggregate sizes and names are admitted before `ZipFile` allocation; TAR headers,
extended metadata and payloads are streamed within finite bounds. Unsupported,
unsafe, oversized, case-aliased or corrupt inputs fail without extraction.

Transfer the two `host.json` receipts intact. On each native host assemble its
own manifest; the roots remain the original exact native paths:

```sh
python3.13 -I qualification/development/prepare.py assemble --linux ABS_LINUX_HOST_JSON --windows ABS_WINDOWS_HOST_JSON --output ABS_FRESH_DEVELOPMENT_JSON
mix snakebridge.qualify develop --manifest ABS_FRESH_DEVELOPMENT_JSON --out ABS_FRESH_COMPARISON_OUTPUT
```

Windows uses the actual prepared `python.exe` and `mix.bat`. Assembly requires
both native preparations, identical source/archive/catalog identities, and real
local package receipts. It verifies the current producer, catalog, oracle,
Rust manifest/lock and complete environment against its own native receipt and
joins every case to the current authoritative oracle and observed successful
command. Two mutually matching stale receipts cannot pass. The resulting
manifest retains both native `toolchains` path/hash commitments and follows the existing
`qualification/ffi/development.schema.json`. The Mix task runs observation,
review, generation, build, signing/seal, actual generated-wrapper invocation and
cleanup comparison; every failure stays a failure. A direct oracle result does
not fill any missing stage. Record first failure, seed/source/environment pins,
minimal reproducer and structural correction before repeating the affected cycle.

## Scope of the negative and resource witnesses

The typed negatives supply a closed value outside the selected native parameter
domain and require `invalid_arguments` at the actual public call boundary. A
negative is not successful merely because the foreign function later raises.
The independent native oracle's type-domain witness performs no foreign call;
the generated guest must refuse before dispatch. Real resource positives create,
use and close/drop the native object, compare every observed operation, release
the generated capability, close its scope and demand exact cleanup. Other
authority/effect-loss/finalizer failure histories remain in the semantic/Q suites.

Known discovery or binding refusals are development findings, never capability
passes or exclusions from this finite denominator. Refresh after structural
repairs, retain all failed/exposed rounds, and select two fresh independent blind
batches only after generic implementation, runner and environment are frozen.
