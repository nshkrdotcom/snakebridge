# Explicit configuration and environment compatibility

Product APIs use arguments, validated keyword options, explicit records and manifests. Host configuration belongs to the application that owns it. Direct runs an explicitly prepared guest with a closed launch profile; calls never activate an environment or install packages. The example runner passes its selected custody configuration file to a separate child VM through `SNAKEBRIDGE_EXAMPLE_CUSTODY`; only `examples/config/runtime.exs` consumes that private runner input. Mix, Cargo, uv and the signed Sub development session retain their own build controls. None selects a deployment implicitly during a generated call.

## Environment resolution

Use SnakeBridge.Env.existing/2 with an explicit absolute interpreter and options. Prepare the environment before starting a [linked deployment](direct.md). Direct invokes Python in isolated mode with the reviewed exports. Runtime calls never install packages.

## Compatibility decisions

Compiler's observation evidence records what was seen. Generated Python authority definitions carry ABI 2 and the native route. Public calls supply per-operation `operation_id` and `interface_id`, never `generation_id`, mandatory observation platform/path/version or mutable deployment labels. `Env.Compatibility.approve/5` asks explicit host policy to approve a deployment, current authority (`authority_id` and `authority_epoch` for a service, or full worker fence for a worker) and an independently verified map from exact operation/interface pairs to binding IDs. `Env.Compatibility.permit/3` resolves a requested pair to the approved binding under that authority. Dispatch requires its own exact-request grant. At dispatch, the executor or worker `admission_policy` supplies current `Snakepit.Core.Admission.Evidence` and `Grant` to `Admission.check/5`. Peer capability advertisements confer no permission, and missing permission rejects before dispatch. The same immutable generated operation contract can be approved across deployments and platforms without forcing non-worker backends to synthesize worker fences. Scoped work remains pinned; cleanup cannot be blocked by an ordinary deployment requirement.

Source and publication selection are explicit build operations, not runtime settings. Integration profiles use trusted config files in isolated fixtures. See [build and release](build_and_release.md).

## Per-owner inputs

| Owner | Controls |
|---|---|
| Context | Explicit target/executor; `budget_ms: 5_000` (1–86400000); `result_policy: :copy`, optional scope, parent trace, requirements and executor options. Each invocation gets a fresh child span. |
| Env | Explicit interpreter or provider; absolute resolved executable and distinct child overrides. Python import-policy variables are rejected. |
| Linked guest | Exact launch profile with `language`, `digest`, `manifest`, `manifest_sha256`, `exports` and tagged local or remote `binding`. Resolution supplies the verified executable and arguments. See [Direct](direct.md). |
| Compiler / Build | Strict missing and stub-only policies; explicit namespace and reserved inventory for publication. ABI 2 and versioned plan encoding contribute to generation identity. |
| Observer | Explicit interpreter and module/symbol selection; CLI `timeout_ms: 10000` (1–300000), `max_output_bytes: 1048576` (1024–16777216). |

Options are explicit and instance-local. Duplicate keys are rejected at Context
and Guest entry points. Approved deployments and scopes retain their own authority;
invocation controls cannot create a new peer identity. Build verification is
integrity checking, not an attestation of publisher trust; a host can pin the
canonical manifest digest through `manifest_sha256:`.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
