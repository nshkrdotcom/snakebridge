# Explicit configuration and environment compatibility

No project-specific OS environment variables configure this product, its source/publication graph, or integration profiles. Use arguments, validated keyword options, explicit records, manifests and ordinary host runtime configuration where genuinely application-wide. Do not replace process-environment dependencies with global application-environment lookups. Standard Mix/Hex variables remain tooling; bundled and installed guest launch use isolated Python. Bundled launch checks selected package origins and accepts explicit absolute `module_roots` for workload imports; installed launch verifies assembled distribution identity. GPU or external library variables may be configured as explicit child-only overrides where required. No implicit Python installation or shell activation.

## Environment resolution

```elixir
alias SnakeBridge.Env
{:ok, resolution} = Env.resolve(%Env.Spec{provider: :existing,
  python: "/opt/python/bin/python"})
{:ok, profile} = SnakeBridge.Guest.profile(resolution: resolution,
  distribution: :installed, worker_id: "gpu", listen: "127.0.0.1:7443",
  token_file: "/run/secrets/worker.token", insecure_loopback: true)
```

`Env.Spec` expresses explicit selection and desired packages/lock identity; `Env.Resolution` carries the local executable, child-only overrides and evidence. uv and venv provide explicit preparation-plan boundaries; actual dependency installation, hardware/wheel selection, richer diagnostics and workflow commands are implementation-phase features. `:existing` handles explicit system/Conda/venv interpreters without activation. No fallback from a missing interpreter. Environment facts supplied by a host/guest are operator evidence, not compatibility proof.

## Compatibility decisions

Compiler's observation evidence records what was seen. Generated Python authority definitions carry ABI 2 and the native route. Public calls supply per-operation `operation_id` and `interface_id`, never `generation_id`, mandatory observation platform/path/version or mutable deployment labels. `Env.Compatibility.approve/5` asks explicit host policy to approve a deployment, current authority (`authority_id` and `authority_epoch` for a service, or full worker fence for a worker) and an independently verified map from exact operation/interface pairs to binding IDs. `Env.Compatibility.permit/3` resolves a requested pair to the approved binding under that authority. Dispatch requires its own exact-request grant. At dispatch, the executor or worker `admission_policy` supplies current `Snakepit.Core.Admission.Evidence` and `Grant` to `Admission.check/5`. Peer capability advertisements confer no permission, and missing permission rejects before dispatch. The same immutable generated operation contract can be approved across deployments and platforms without forcing non-worker backends to synthesize worker fences. Scoped work remains pinned; cleanup cannot be blocked by an ordinary deployment requirement.

Source and publication selection are explicit build operations, not runtime settings. Integration profiles use trusted config files in isolated fixtures. See [build and release](build_and_release.md).

## Per-owner inputs

| Owner | Controls |
|---|---|
| Context | Explicit target/executor; `budget_ms: 30000` (1–86400000); `result_policy: :copy`, optional scope, parent trace, requirements and executor options. Each invocation gets a fresh child span. |
| Env | Explicit interpreter or provider; absolute resolved executable and distinct child overrides. Python import-policy variables are rejected. |
| Guest | Exactly one `python` or `resolution`; worker, listen and token file required. `distribution: :bundled`; `module_roots: []` (bundled only); TLS by default. `session_ttl_ms: 30000` (300–300000), `max_frame_bytes: 8388608` (4096–8388608), `maximum_concurrent_rpcs: 32` (2–128), `trust_profile: :contract_bound` requires an absolute `export_table`. Use `:trusted_dynamic` explicitly for reflection or `:constrained_service` for named adapters. |
| Compiler / Build | Strict missing and stub-only policies; explicit namespace and reserved inventory for publication. ABI 2 and versioned plan encoding contribute to generation identity. |
| Observer | Explicit interpreter and module/symbol selection; CLI `timeout_ms: 10000` (1–300000), `max_output_bytes: 1048576` (1024–16777216). |

Options are explicit and instance-local. Duplicate keys are rejected at Context
and Guest entry points. Approved deployments and scopes retain their own authority;
invocation controls cannot create a new peer identity. Build verification is
integrity checking, not an attestation of publisher trust; a host can pin the
canonical manifest digest through `manifest_sha256:`.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
