defmodule SnakeBridge.RemoteWorkerTest do
  use ExUnit.Case, async: true
  alias Snakepit.Core.Outcome
  @moduletag :remote

  test "a separately operated TLS endpoint uses the same generated public binding" do
    config = Application.fetch_env!(:snakebridge_runtime_fixture, :remote)
    endpoint = Keyword.fetch!(config, :endpoint)
    worker = Keyword.fetch!(config, :worker_id)
    token_file = Keyword.fetch!(config, :token_file)
    ca = Keyword.fetch!(config, :cacertfile)

    {:ok, catalog} = SnakeBridge.Authority.catalog("remote-python", "remote", [SnakeFixture.Generated])
    start_supervised!(
      {Snakepit.Runtime,
       name: __MODULE__.Host, registry: __MODULE__.Registry,
       authority_id: "remote-test",
       pools: [],
       workers: [
         [
           id: worker,
           catalog: catalog,
           admission_policy: fn request, authority, access ->
             bindings = SnakeFixture.Generated.__snakebridge_bindings__()
             {:ok,
              %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: "remote", isolation: :external, bindings: bindings},
              %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: "remote", request: request, access: access}}
           end,
           binding: Snakepit.GRPC.Binding,
           binding_options: [
             endpoint: endpoint,
             worker_id: worker,
             token_file: token_file,
             tls: [cacertfile: ca]
           ],
           ownership: :attached
         ]
       ]}
    )

    target = Snakepit.worker(worker, authority_id: "remote-test")

    {:ok, context} =
      SnakeBridge.context(target,
        executor_options: [runtime: Snakepit.Runtime.ref(authority_id: "remote-test", registry: __MODULE__.Registry)],
        budget_ms: 10_000,
        trace: Snakepit.trace(trace_id: "remote-trace", span_id: "remote-call")
      )

    assert %Outcome{
             status: :completed,
             value: %Snakepit.Core.Value.Extension{
               namespace: "python",
               name: "dict",
               value: [
                 ["value", 21],
                 ["kwargs", %Snakepit.Core.Value.Extension{name: "dict", value: []}]
               ]
             },
             trace: trace
           } =
             apply(SnakeFixture.Generated, :echo, [context, [21], %{}])

    assert trace.trace_id == "remote-trace"
  end
end
