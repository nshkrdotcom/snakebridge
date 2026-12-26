# Verification and evidence

Use the [contract consumer](contract_development.md) and [build/release qualification](build_and_release.md). Keep evidence with source revisions, platform, executable and dependency digests, seed, actual configuration and observed limits.

The neutral consumer covers execution laws without a guest. The Sub adapter consumer exercises real asynchronous custody. The shared frame corpus checks three codecs. The Bridge consumer runs generated Python and Rust against persistent external guests, including contention, failures, resource publication and target-specific shutdown. Compare the pinned path with Full using pooling disabled. Never infer physical cleanup from a logical result.

Run the [development examples](https://github.com/nshkrdotcom/snakebridge/tree/main/examples) on Linux and native Windows. Verify each combination separately. Linked clients stay on the original VM. Independent clients use private local storage or an authenticated native agent. Check Linux process-group or Windows Job evidence on the execution host. A controller restart can restore custody for cleanup only. Durable jobs and installed packages have separate gates.

The root `mix test` and `mix ci` select only the projects listed explicitly in
`mix.exs`. The dependency-boundary check uses the same project set. Compiler
model tests cover implemented validation and planning, not execution of
unimplemented language or deployment profiles. The runtime, generated consumer,
prepared guest and public examples have separate integration gates. A new
project enters ordinary QC only when its implemented boundary is reviewed and
added to the workspace.
