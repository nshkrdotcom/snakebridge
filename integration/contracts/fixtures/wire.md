# Managed reference guest requirements

These fixtures describe a build target. The guest hosts and instrumented readers are pending. Never ship these operations or command switches to consumers.

Build `stage/reference_guest[.exe]` with the generated Reference.Rust and Reference.Hex dispatch tables. Build `stage/reference_peer.py` as the isolated Python launcher for negative cases. Both use the actual launch handshake and session SDK. Normal Python calls use the standard managed launcher. The fixture entry points register the actual serving reader in `READER` or `serving_reader` at dispatch. Derive the label from the active implementation, never from the requested option. Socket and gRPC launches keep Sub console traffic limited to bootstrap and diagnostics.

## Wire probes

The test-only argv tail is `--contract-probe MODE RECEIPT PORT`. Run one probe per fresh session. Keep credentials in the normal private bootstrap channel. The receipt is a private, per-case file. Append the ASCII mode exactly once after reaching the specified boundary. Missing receipts fail the case even when connection fails.

| Mode | Required peer action |
|---|---|
| wrong-proof | Present a deliberately invalid launch proof using the canary `private-probe-canary`. Record the attempted handshake. |
| wrong-release | Authenticate with current launch material but present a different release from the one approved for the generated guest. Record the attempted handshake. |
| fragment | Split a legal response across header and body writes, including a split UTF-8 sequence. While stdout is paused, write more stderr than a pipe can hold. Resume with the remaining bytes together. Record before finishing the response. |
| oversize | After the recorded effect, announce an over-limit frame length. Send no body. |
| truncate | After the recorded effect, send only a prefix of the reply and close stdout. |
| stall | Read the start of the large data frame and stop consuming stdin. Signal `!` on a loopback connection to PORT. Hold it open until terminated, with a 15-second outer watchdog. |

Pipe writes may be combined or divided by the OS. Preserve the logical byte sequence for the positive case. For a retained-output gap, the Sub adapter must report a discontinuity before decoding any later bytes. A missing suffix at EOF exercises truncation separately. Keep the probes outside the production API.

For the gap case the test wraps the optional stdio input function
`binding_options: [read: reader]`, with the same signature as `Sub.read/4`.
Use the ordinary reader by default. This is a proposed binding adapter seam.
The wrapper acknowledges real output once the guest has recorded the effect
and re-reads the old cursor. The check requires a real Sub gap receipt.
