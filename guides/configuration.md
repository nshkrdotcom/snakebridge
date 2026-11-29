# Explicit configuration and environment compatibility

No project-specific OS environment variables configure this product, its source/publication graph, or integration profiles. Use arguments, validated keyword options, explicit records, manifests and ordinary host runtime configuration where genuinely application-wide. Do not replace process-environment dependencies with global application-environment lookups. Standard Mix/Hex variables remain tooling; controlled child-process `PYTHONPATH` is necessary only to load uninstalled bundled assets. Installed guests use isolated Python module launch. GPU or external library variables may be configured as explicit child-only overrides where required. No implicit Python installation or shell activation.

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

Compiler's observation evidence records what was seen. Generated descriptors carry ABI 1, exact Python semantic lowering and generation ID, never mandatory observation platform/path/version or mutable deployment labels. `Env.Compatibility.approve/4` asks explicit host policy to approve the generation and the current worker fence with recorded evidence. For a real endpoint obtain the fence with `Snakepit.Core.Requirements.fence(eligibility)`; approval is local policy, not a remote credential. `Env.Compatibility.approvals/1` groups approved records as generation -> allowed fence list. A Context supplied with `generation_approvals:` enforces matching approval for generated calls; unknown generation or changed worker/session cannot execute through that approval. Core matches only neutral host-side constraints. Omission of approvals chooses structural-only execution, not an attestation of package compatibility. Hosts requiring compatibility explicitly supply approvals; they must recreate/update them when policy or evidence changes. The same immutable generated source can be approved for several platforms. Scoped work remains pinned; cleanup cannot be blocked by an ordinary deployment requirement.

Source and publication selection are explicit build operations, not runtime settings. Integration profiles use trusted config files in isolated fixtures. See [build and release](build_and_release.md).
