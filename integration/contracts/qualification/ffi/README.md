# Blind FFI evaluation

Use the Mix task in integration/contracts and the [thresholds](protocol.json).
Prepare verified detached packages and native oracles independently. Use
`mix snakebridge.qualify tools` to capture actual tools, including separate observer_environment and python_environment roots, and `develop` for
exposed families. Use `freeze` before revealing any unseen cases. Freeze
the candidate, inputs, oracle, expected refusal stage and reason. Run each
batch on native Linux and Windows with `run`, then `verify` across both.
See the task and Qualification.Batch for arguments and field validation.

Require two disjoint batches of ten unseen families per language and host.
Each must reach 9/10 selection-only, 18/20 positives, 10/10 exact refusals
and zero hard failures. Count unsupported positives as misses. A failed
oracle or false acceptance blocks the gate. Keep the original score after
reveal and move exposed examples into development only.
