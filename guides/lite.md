# Start with SnakeBridge Lite

Use apps/snakebridge_lite as a Mix path dependency. Its only direct dependencies are Runtime and Snakepit Lite. No Full app, pool, durable store, gRPC, Sub, environment resolver, compiler or observer is required for the minimal graph. Runtime includes Python semantic source. Loading it starts no interpreter.

For a host-supplied executor, use a local target and a borrowed client.

    target = %Snakepit.Core.Target{authority_id: "app", selector: {:backend, "compute"}}
    {:ok, client} = SnakeBridge.Lite.bind(target, MyExecutor)
    Client.Text.normalize(client.context, "sample")
    :ok = SnakeBridge.Lite.stop(client)

Only invoke/3 is mandatory. The executor must check operation contract, isolation and deployment admission (`Snakepit.Core.Admission.check/5`) and settle the original attempt. Scope controls reject an incomplete resource protocol before dispatch. Full can inject the same executor with SnakeBridge.context(target, executor: MyExecutor).

## Persistent guests

Choose the additions in your host mix.exs. Example paths assume a host beside both repositories.

    {:snakebridge_lite, path: "../snakebridge/apps/snakebridge_lite"},
    {:snakepit_worker, path: "../snakepit/core/snakepit_worker"},
    {:snakepit_sub, path: "../snakepit/extensions/snakepit_sub"},
    {:snakepit_grpc, path: "../snakepit/extensions/snakepit_grpc"},
    {:snakebridge_channel, path: "../snakebridge/core/snakebridge_channel"},
    {:snakebridge_observer, path: "../snakebridge/tools/snakebridge_observer",
      only: :dev, runtime: false}

Keep Sub for managed children. Drop the channel and gRPC when a Rust socket binding is sufficient. Generate with the observer in the build environment only. [Generation guide](multilingual.md) covers inputs and docs.

    {:ok, supervisor} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, python} = SnakeBridge.Lite.connect(supervisor, :python,
      id: "analysis", custody: :attached, catalog: python_catalog, admission_policy: policy, binding_options: grpc_options)
    Client.Math.sqrt(python.context, [81], %{})
    SnakeBridge.Lite.stop(python)

The attached Python server must already have its matching export table. For managed Python, supply `export_table: absolute_path` to Lite. The trusted bootstrap adapter must pass the selected profile and authenticated table to the guest. A separate `admission_mode: :trusted_dynamic` Python client has no table. Use it only for explicitly authorized reflection. A generated client cannot fall back to it.

For managed execution supply executable and a trusted bootstrap adapter. Defaults are Sub Direct with :socket for Rust or :grpc for Python. The adapter receives guest metadata in opts[:guest], separate from transport options. Built-in managed bootstrap remains deferred. Every persistent endpoint gets a distinct PID pin. Reuse a context across calls, never across replacements.

## Full

Select apps/snakebridge instead. It selects core/snakepit, with registry, pools, durable jobs and managed recovery. After starting the configured Full runtime, acquire a context using SnakeBridge.context(Snakepit.pool("analysis")). The generated Client.Math.sqrt call remains identical. Use the pool's lifetime policy instead of a Lite stop handle.

Lite and Full must coexist in one dependency graph with a single canonical owner per shared OTP app, module and private asset. Never ship overlapping flat packages or rewrite Lite edges to Full. See [the architecture decision](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/20261219/lite.md).

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.

## Install a release once

For each approved deployment, build its authority catalog at composition time.
A local application can reuse one immutable catalog across independent endpoint
owners. Each instance keeps its own session, scope table and fencing.

    {:ok, python_catalog} =
      SnakeBridge.Authority.catalog(release_pin, deployment_id, [Client.Math])

    {:ok, client} = SnakeBridge.Lite.connect(supervisor, :python,
      executable: python, export_table: table, bootstrap: bootstrap,
      catalog: python_catalog)

    Client.Math.sqrt(client.context, [81], %{})

Supply the Rust host and catalog in the same way, omitting the Python table.
The host verifies the actual release first. The generated metadata function
`__snakebridge_definitions__/0` supplies host definitions. The guest checks
its independently installed native exports. The invocation carries neither
the catalog nor a function. For a borrowed executor, install the same catalog
on the executor side of `Lite.bind/3`. Keep authority state outside the request.

Dedicated Sub Direct copied calls use static local approval. Attached,
delegated, scoped and shared deployments use explicit host authorization.
Pass `admission_policy: policy` to apply restrictions. A supplied policy
always applies. `policy.(request, authority, access)` checks the actual principal, scope,
semantic input, selected dispatch and binding. It returns current deployment
evidence and a grant including this exact access. Use a dedicated local
application principal by default. A host serving multiple subjects configures
`principal_resolver` from trusted session state. A failed lookup denies work.
Owner liveness and cleanup remain separate. See [execution authority](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/execution-authority.md).
