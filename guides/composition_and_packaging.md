# Composition, guest deployment and packaging

## Native roles

The tooling-only root coordinates three ordinary Mix projects under `apps/` and `core/`. Compiler has no dependencies. Runtime depends on Pit Core and an injected executor at source level. Composition adds the default integration, guest launch profile and explicit observer/build effects. There is no Bridge registry, session manager or application-wide worker supervisor to start.

A source host using `SnakeBridge.context/2`'s default executor includes `core/snakepit` explicitly. A runtime-only source consumer supplies another Core-compatible executor and need not import Worker, Pool or gRPC. A compiler-only build needs neither runtime nor Python. The two integration Mix projects are verification consumers outside Weld discovery and outside the production graph.

The initial published product intentionally brings all Bridge components together and depends on the full `snakepit` product. Source independence does not imply an independently lean Hex install. That is the accepted cost of publishing only two artifacts.

## Explicit source/publication choice

`SNAKEBRIDGE_DEPENDENCY_MODE=source` is the native default. Runtime then depends on the sibling `snakepit/core/snakepit_core` project. `published` selects an ordinary versioned `:snakepit` dependency before Weld probes the source graph. Unknown values fail. This is independent of `MIX_ENV` and the existence of a source directory.

This small build adaptation is necessary because the supplied Weld schema does not rename a native dependency application from `:snakepit_core` to `:snakepit`. A Hex package alias alone would retain the wrong app identity. It is not acceptable to solve that mismatch by copying Core into Bridge. The publication wrapper selects the mode explicitly; the generated product must contain only its fixed normal `:snakepit` dependency. Real Weld mode propagation and qualification remain unrun here.

Weld's root is `apps/snakebridge`; its internal closure is Runtime and Compiler. The resulting package and OTP app remain `snakebridge`. The projected artifact must contain no Pit modules, Pit private assets, source-path dependency, private component dependency, Blitz or Weld. Native leaf builds remain independent, and root tooling caches are separated by dependency mode.

## Python deployment

Bridge owns three Python packages with distinct responsibilities:

| Package | Owner | Lifetime |
|---|---|---|
| `snakebridge_guest` | Runtime | Semantic calls, strong object references, scopes and cursors for one guest lifetime. |
| `snakebridge_channel` | Composition | gRPC process/session admission and wire mapping around the guest. |
| `snakebridge_observe` | Composition build tools | Explicit bounded observation subprocess; no normal runtime role. |

`SnakeBridge.Guest.profile/1` returns command/arguments/environment without launching or installing anything. It finds private assets through the applications that actually own its modules, so it works with separate source apps and the flat surviving app. There is no source-path fallback after installation. The owning lifecycle provider or external manager consumes that profile.

In a source checkout the guest's Python import path includes Runtime's and Composition's `priv/python` directories. In a flat product they merge into one `priv/python`. An external deployment copies/packages these guest assets into its own pinned Python environment and installs the explicitly declared gRPC dependencies. This design creates no separate PyPI release and performs no implicit `pip` or environment creation during `mix compile` or application startup.

Run the same `python -m snakebridge_channel` command locally or on another machine. Configure the bind address, stable worker ID, token file, TLS certificate/key and optional client CA. The default network policy requires TLS; named loopback-only insecure mode is for explicit local fixtures. A remote operator owns host resource limits and process replacement. The initial Systemd provider is one optional local owned profile, with its own documented host requirements. Endpoint readiness remains an authenticated channel handshake after OS launch.

No package boundary or command profile turns Python into a security sandbox. CPython imports and invoked code execute with the guest's account privileges. Credentials, filesystem access and resource bounds belong to the deployment owner. The protocol limits decoding and authority; it does not fabricate isolation from arbitrary native guest code.

## Verification is composition-specific

The [build and release guide](build_and_release.md) defines exact native, schema, real runtime, Weld, detached-path and signed-Hex commands. The source fixture demonstrates direct workers, two independently configured pools, a replaceable service and generated calls through the actual public runtime. Remote TLS and owned Systemd profiles are explicit separate selections. The detached consumer reruns the same caller acceptance tests against actual product assets; a path build is not reported as a Hex install.

The full qualification scripts reject absent prerequisites with a blocked result. Python unit tests and static graphs cannot establish successful BEAM compilation, source-mode propagation through Weld, or downstream coexistence. See [verification](verification.md) for the evidence actually obtained.

Sources: `0220_mix_composition_and_rebuild_spec.md`; `weld_guides.zip::guides/manifest_reference.md`; `weld_guides.zip::guides/release_process.md`; `weld_guides.zip::guides/consumer_repo_integration.md`; `med_ex-20261128-112000(1).zip::build_support/weld.exs`; `med_fabric-20261128-112000(1).zip::examples/hex_smoke/README.md`.
