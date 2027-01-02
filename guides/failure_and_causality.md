# Failure, ownership, and trace causality

`SnakeBridge.Runtime` validates and surfaces Snakepit core outcomes without masking uncertainty. It never converts a dropped connection into `{:ok, nil}`, never replays an in-flight foreign call automatically, never turns arbitrary remote error strings into BEAM atoms or dynamic exception modules, and never treats a trace span ID as an idempotency token.

## Outcome matrix and resource consequences

| Observed boundary event | Settlement status | Consequence for caller and scoped handles |
| --- | --- | --- |
| Local option or type failure, stale handle, pre-dispatch refusal | `:rejected` | This attempt did not run foreign code. Check the reason before submitting a new attempt. |
| Correlated PG3 result or structured `foreign_error` | `:completed` | Inspect both the value and error. A completed call can raise in the guest. A valid copied value can remain usable even if cleanup fails. |
| Transport or authority loss with possible execution | `:unknown` | The effect may have committed. Reconcile at the system that owns the effect. |
| Pool coordinator failure | Depends on dispatch evidence | A proven pre-dispatch refusal is `:rejected`. If execution is possible and no result can be established, the outcome is `:unknown`. |

A fresh guest has a new application identity. Reclaiming Independent custody can preserve the original native session and incarnation for inspection or cleanup. It cannot restore the guest's application session or make an old handle valid again.

## Scoped cleanup has its own settlement

Open a scope with `SnakeBridge.open_scope/2` and use the returned scope in the context for every operation on its handles. If creation is uncertain, `:scope_open_unknown` means the caller lacks a usable scope receipt.

Inspect the outcomes from `close_scope/1`, `release/2` and `close_cursor/2`. Dropping the local struct gives no evidence of guest cleanup. A failing finalizer can produce a completed foreign error and quarantine the endpoint. Preserve valid copied results separately from outstanding cleanup obligations.

## Causal trace propagation

`SnakeBridge.Context` accepts a parent trace. The runtime creates a child span for a call or starts a trace when no parent was supplied. Use the request ID, attempt ID and span to correlate the local outcome with the guest's records.

For dispatched calls, the PG3 invocation body carries `request_id`, `attempt_id` and `trace`. A local refusal can still have identifiers. Their presence alone cannot establish that a guest received or executed the call.

Trace context is strictly for causal observation, never authorization or deduplication. Keep credentials, raw payloads, and unbounded user maps out of trace metadata.

## Copy limits, stop receipts and retries

- A result can exceed a copy limit **after** the operation took effect. A correlated `foreign_error` can report that failure as `:completed`. If a reply is lost and execution is uncertain, preserve `:unknown`.
- A BEAM monitor's `DOWN` proves that the monitored process exited. Keep the receipt from `SnakeBridge.Direct.stop/1` to establish whether the OS process group or Windows Job was cleaned up.
- Reconnecting restores communication. Before repeating a write with an unknown outcome, check the destination's transaction key or other durable evidence of the effect.

See [`foundations.md`](foundations.md) for the formal settlement invariants.
