defmodule SnakeBridge.RemoteWorkerTest do
  use ExUnit.Case, async: false
  alias SnakeBridge.RuntimeFixture.Bindings
  alias Snakepit.Core.Outcome
  @moduletag :remote

  test "a separately operated TLS endpoint uses the same generated public binding" do
    endpoint = System.fetch_env!("SNAKEBRIDGE_REMOTE_ENDPOINT")
    worker = System.fetch_env!("SNAKEBRIDGE_REMOTE_WORKER_ID")
    token_file = System.fetch_env!("SNAKEBRIDGE_REMOTE_TOKEN_FILE")
    ca = System.fetch_env!("SNAKEBRIDGE_REMOTE_CA_FILE")
    Bindings.compile()

    start_supervised!(
      {Snakepit.Runtime,
       authority_id: "remote-test",
       pools: [],
       workers: [
         [
           id: worker,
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
        budget_ms: 10_000,
        trace: Snakepit.trace(trace_id: "remote-trace", span_id: "remote-call")
      )

    assert %Outcome{status: :completed, value: %{"value" => 21}, trace: trace} =
             apply(SnakeBridge.RuntimeFixture.Generated, :echo, [context, [21], %{}])

    assert trace.trace_id == "remote-trace"
  end
end
