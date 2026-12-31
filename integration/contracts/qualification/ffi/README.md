# Frozen FFI campaign inputs and receipts

These files are the source-owned closed schemas for the private `mix snakebridge.qualify` task. They are ordinary source. `freeze.json`, revealed case manifests, tool captures, actual native-oracle receipts and result records are empirical inputs/outputs and are created only from actual prepared artifacts. No example hash or guessed passing record is supplied.

## Source and schema owners

| File | Meaning |
|---|---|
| protocol.json and protocol.schema.json | Exact fixed protocol, stages, hosts, language/family denominators, thresholds, pins and correction laws. Freeze refuses an alternate semantic protocol. |
| tools.schema.json | Actual native tool capture inputs and executed tool/environment receipt. Every tool has exact executable hash and version observation; the whole private Python environment and Rust observer are frozen. |
| freeze.schema.json | Both freeze-inputs and immutable freeze receipts. Full replacement source inventories, approved policy, this protocol, prepared package receipts, lock hashes, native tools, development oracles and retained exposed rounds are committed. |
| batch.schema.json | Independently selected post-freeze batch with exactly20 families:10 per language. Exactly selection_only, declared and negative cases per family. Native host routes for the same package bytes/source oracle are explicit. |
| development.schema.json | Exposed source-owned development campaign with at least12 genuinely independent families per language and actual native oracles. These families cannot later count as blind. |
| result.schema.json | Per-host/batch receipt, every case and stage, first failure, observed value/effect/cleanup facts and command evidence. Successful positive records require actual native and generated-client commands. |

The Elixir parser rejects duplicate JSON keys and bounded file/tree violations. Semantic validators additionally enforce exact role counts, independent family disjointness, frozen identities, native host target, selected package and tool bytes, exact native-oracle evidence, and required completed stages. JSON schema shape alone is not acceptance. `Results` checks all denominators and hard failures independently for each required cell.

The approved `entry` is the normal observer library input. Selection-only entries contain selectors and immutable environment/build/policy facts only; types, adapters, conversion hints, rename/receiver/generic overrides and other declarations are excluded from that role. Declared cases may use supported explicit author declarations fixed before reveal. An unknown or unsupported positive remains a failed positive. No hand-written wrapper or library-specific fallback is used by the runner.

## Native preparation and freeze

Run on actual native Linux and native Windows, after the complete generic implementation and fixtures have stabilized:

```sh
mix snakebridge.qualify tools --manifest ABS_TOOLS_INPUTS --out ABS_TOOL_RECEIPT
mix snakebridge.qualify develop --manifest ABS_DEVELOPMENT_INPUTS --out ABS_FRESH_DEVELOPMENT_DIRECTORY
mix snakebridge.qualify freeze --manifest qualification/ffi/freeze.json --out qualification/results/freeze.json
```

Tools are explicit installed executables. The receipt requires OTP29.1.2, Elixir1.20.5, Rust1.98.0 and Python3.13+. Native architecture is observed separately; WOW64 or emulation cannot fill a native target cell. The prepared private Python environment contains the actual foreign packages and both installed SDK2s. Development manifests require both native-host `toolchains` path/hash commitments to actual `snakebridge.ffi.tools/1` captures; the local receipt, executable pins and complete private environment inventory are reverified before and after every case. Matching upstream version strings do not substitute for those installed bytes. `source_roots` is exactly Sub, Snakepit and SnakeBridge. The frozen policy file states the supported envelope and permitted author declarations; it is not rewritten after reveal.

The single DIST-C05 preparation/verification coordinator must have produced a completed prepublication artifact receipt. Freeze pins actual package and verification receipt bytes. The FFI pipeline rebases a copied capsule by its original recorded root, verifies each SDK archive, byte inventory and executable-mode intent where meaningful, and allows only the three verified extracted SDK directories as fixture-root Cargo patches. Every other dependency is an actual registry dependency, resolved into the case-local lock with the approved offline cache/source replacement. The public normalized package manifests remain unchanged. A live sibling SDK path, missing archive, unverified package receipt or unauthorized path dependency fails before the foreign case.

Each exposed-round commitment points to its retained exposure receipt; all are reverified and excluded from future blind families. Host-local rebase paths in `frozen_inputs` may relocate protocol/policy/package/oracle/lock/exposure files without changing their bytes or frozen semantic identity. They cannot substitute a file or silently omit a former failure.

## Independent reveal and original native oracles

An independent selector chooses two fresh disjoint batches only after the freeze ID exists. Each family identifies the original upstream family, package name/version/source/license and the actual package archive SHA256. Linux and Windows archive paths may differ, but must contain the same immutable upstream archive bytes. Forks, alternate versions, repeated examples and several entry points of one package do not create independent families.

The selector records an actual context ID, post-freeze selection ID, exact canonical family-list commitment and a complete exposure ledger. For every case, both native hosts have explicit source/executable routes and pins plus an actual pre-reveal oracle receipt. That receipt binds target, package/source/executable, frozen ID, selector and executed_passed native behavior. A hash without a completed oracle cannot pass. The direct oracle uses the real foreign API independently of the Bridge converter, state table and runner; it observes native values/errors/effects/cleanup before reveal.

Native oracle invocation is fixed: Python uses the pinned interpreter with `-I ORACLE_SOURCE`, Rust uses the pinned native oracle executable. Both receive their predefined argv plus `--root CASE_NATIVE_DIRECTORY --output OBSERVATION_JSON`. The output schema is `snakebridge.ffi.observation/1` with status, ordered values, effect-file byte observations, live_objects and cleanup. Values use explicit bytes_hex and handle-kind markers where applicable, so native pointers/process-specific IDs do not become an equality oracle. Effects and resource cleanup are independent observations, never inferred from exit0.

Generated-client scenarios consist only of open_scope, reviewed exported `_outcome` calls, release and close_scope. Arguments may include explicit bytes_hex, earlier saved references and named case-local effect paths. No callback or executable text is accepted. Names, action count, file count/size, command output and original phase deadlines are bounded. Unknown observations preserve the original directory and cleanup responsibility.

## Execute and verify

```sh
mix snakebridge.qualify run --batch qualification/ffi/blind-batch-1.json --frozen qualification/results/freeze.json --host linux --out qualification/results/linux-b1.json
mix snakebridge.qualify run --batch qualification/ffi/blind-batch-2.json --frozen qualification/results/freeze.json --host linux --out qualification/results/linux-b2.json
mix snakebridge.qualify verify --results qualification/results --require-hosts linux,windows --require-batches 1,2
```

Native Windows runs the identical batch/freeze source with `--host windows` and its actual routes. The CLI writes the named result JSON and an adjacent fresh `.artifacts` directory. Exposure is recorded durably before any case starts. Every case checks frozen source/tool/environment identity before and after its actual oracle→observation→review→generation→build→seal→launch→call→cleanup route. Generated files are declared outputs outside the immutable source set, carry their own exact hashes, and may differ by native host.

For each language×batch×host separately, acceptance requires at least9/10 selection-only, at least18/20 total positives, exactly10/10 correct negatives and zero hard failures. Missing records remain open; duplicate or tampered records fail. A negative passes only at its frozen expected stage/reason with no observed effects or resource debt. Unexpected crashes, wrong accepted values/effects, leaked references or cleanup and replay are hard failures. A positive refusal/build error/timeout never leaves its denominator.

Command timeout/output overflow is an unresolved tool-ownership receipt. Closing an Erlang port does not establish child/descendant cessation. Preserve the exact workspace and process identity for bounded cleanup by its real owner; do not delete a directory or reuse a namespace to manufacture closure. Real guest cleanup and native containment are separate facts.

If source, declaration policy, runner, tool/environment or a case changes after reveal, retain the entire failed/exposed round. Correct the generic owner, add minimized exposed regressions to development, rerun affected owner tests, freeze a new exact revision and obtain fresh independent holdouts. Do not tune a revealed package and call it the same blind pass.
