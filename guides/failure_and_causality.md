# Failure, ownership and causality

The runtime returns Core outcomes unchanged when they validate against the request. It never translates a lost result into a successful `nil`, retries an arbitrary effect, or treats a trace ID as an idempotency key. Error values remain bounded data; remote strings do not create atoms or exception modules.

## What the caller can conclude

| Observation | Meaning | Resource consequence |
|---|---|---|
| Local validation or explicit no-dispatch refusal | Rejected | No execution on this attempt; existing scopes remain subject to their own lifetime. |
| Matching guest value or Python exception | Completed | Python may have performed effects; returned handles can become stale immediately afterward. |
| Timeout/loss after possible dispatch | Unknown | Endpoint becomes ineligible; attached/owned cleanup follows its separate authority contract. |
| Pool coordinator loss | Caller may receive unknown | Endpoint and its scopes can survive; no durable result service is implied. |
| Endpoint/guest replacement | Old authority or incarnation is gone | Old scopes/handles cannot be used against the replacement. |
| Owner PID dies | Pending work withdrawn or active work uncertain | Endpoint initiates cleanup for that owner's resources. |

`close_scope` and `release` share invocation’s settlement validation and exception handling. They allocate identity once at the Bridge edge and retain it if an executor fails or returns an invalid reply. `open_scope` confirms a validated descriptor or returns an error correlated to the same request/attempt/trace; uncertain creation is `:scope_open_unknown`.

`close_scope` and `release` have meaningful outcomes too. A caller cannot regard a resource as safely reclaimed merely because an Elixir map entry disappeared. A guest exception during cleanup is not an acknowledgement that all finalizers completed.

## Tracing through every path

Context retains an optional caller-supplied parent trace. Each invocation gets a new child span, request ID and attempt ID; without a parent, that invocation starts a new trace. The resulting trace, span/parent and bounded metadata pass through the generated wrapper, language lowering, target selection, selected carrier, guest operation and outcome. The trace also survives rejected and unknown outcomes.

The caller sends the request to the reserved member directly. The endpoint verifies caller identity independently of trace data. An owner-down cleanup carries its cause trace. The lifecycle custodian receives causal metadata when owned reclamation follows uncertainty. A later telemetry exporter can create child spans; it cannot make a new root trace at every layer or become an execution-state authority.

The default constructors use conventional hexadecimal trace/span identifiers; Core accepts bounded supplied IDs. Metadata is small and explicit. Do not put credentials, payloads, object reprs, or unrestricted user dictionaries in tracing metadata. There is no claim that an OpenTelemetry exporter, collector or distributed trace store is already configured by the skeleton.

## Copy limits and stop evidence

The linked Python guest reports a completed foreign error when a copied result exceeds a declared conversion limit. Pit can also abort publication of an oversized unscoped, handle-free reply and send a small completed error. Wrong types, uncertain resources and a lost terminal frame retain their original integrity and quarantine rules. A completed error can follow an effect. Do not retry automatically.

Keep the actual stop receipt. An immediate stop may confirm physical cleanup. After the Direct endpoint exits, stop can return `{:error, :unavailable}`. A monitor DOWN confirms endpoint death only. It proves neither process-group cleanup nor a leak.

## Reconnect and retry are different decisions

Reopening a transport can leave the guest's old operation unresolved. New Hello/session and incarnation evidence are required; old handles do not become valid because a transport reopened. The initial profile refuses same-incarnation recovery after endpoint uncertainty. An attached worker remains the external operator's process. An owned endpoint renews its custody pair before accepting a replacement.

Only the application can decide whether a new attempt is safe after unknown execution. Side-effect deduplication must live at the actual effect boundary if exactly-once behavior is required. Durable jobs, persisted results, resource migration and cluster failover are outside this synchronous invocation contract.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
