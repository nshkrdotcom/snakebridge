defmodule SnakeBridge.RuntimeFixtureTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Runtime
  alias SnakeBridge.RuntimeFixture.{DirectSelector, Server}
  alias SnakeFixture.Generated
  alias Snakepit.Core.{Handle, Outcome}
  @moduletag :grpc
  @moduletag timeout: 60_000
  @compile {:no_warn_undefined, SnakeFixture.Generated}

  setup do
    root = Path.join(System.tmp_dir!(), "snakebridge-live-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    token = Path.join(root, "token")
    File.write!(token, Base.encode64(:crypto.strong_rand_bytes(32)))
    File.chmod!(token, 0o600)
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root, token: token}
  end

  defp launch(id, token, mode \\ :contract_bound) do
    flags = case mode do
      :contract_bound -> ["--export-table", SnakeBridge.RuntimeFixture.Bindings.table(token)]
      :trusted_dynamic -> ["--trust-profile", "trusted_dynamic"]
    end
    server = start_supervised!(Server.guest(id, token, flags) |> then(&{Server, &1}))
    ready = Server.ready(server)
    catalog = if mode == :contract_bound do
      {:ok, c} = SnakeBridge.Authority.catalog("fixture-python", "fixture", [SnakeFixture.Generated])
      c
    end
    admit = fn request, authority, access ->
      bindings = SnakeFixture.Generated.__snakebridge_bindings__()
      {:ok,
       %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: "fixture", isolation: :external, bindings: bindings},
       %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: "fixture", request: request, access: access}}
    end

    {server,
     [
       id: id,
       admission_mode: mode,
       catalog: catalog,
       admission_policy: admit,
       binding: Snakepit.GRPC.Binding,
       binding_options: [
         endpoint: ready["endpoint"],
         worker_id: id,
         token_file: token,
         insecure_loopback: true
       ]
     ]}
  end

  defp ctx(target, scope \\ nil) do
    {:ok, value} =
      SnakeBridge.context(target,
        budget_ms: 5000,
        scope: scope,
        trace:
          Snakepit.trace(
            trace_id: "fixture-trace",
            span_id: "fixture-call",
            metadata: %{"correlation_id" => "fixture-correlation"}
          )
      )

    value
  end

  test "one generated binding reaches two independently managed direct endpoints with no pools",
       %{token: token} do
    {_, first} = launch("one", token)
    {_, second} = launch("two", token)

    start_supervised!(
      {Snakepit.Runtime, authority_id: "direct", workers: [first, second], pools: []}
    )

    for worker <- ["one", "two"] do
      context = ctx(Snakepit.worker(worker, authority_id: "direct"))
      assert %Outcome{status: :completed, value: 3.0} = Generated.sqrt(context, [9], %{})

      assert %Outcome{
               status: :completed,
               value: %Snakepit.Core.Value.Extension{
                 namespace: "python",
                 name: "dict",
                 value: [
                   ["value", nil],
                   [
                     "kwargs",
                     %Snakepit.Core.Value.Extension{
                       namespace: "python",
                       name: "dict",
                       value: [["timeout", 4]]
                     }
                   ]
                 ]
               }
             } =
               Generated.echo(context, [nil], %{"timeout" => 4})

      assert %Outcome{status: :rejected} =
               SnakeBridge.call(context, "snakebridge_fixture", "echo", [nil], %{"timeout" => 4})
    end

    assert Registry.select(Snakepit.Registry, [{{{:_, :pool, :_}, :_, :_}, [], [true]}]) == []
  end

  test "two named pools retain independent settings and an endpoint scope survives pool restart",
       %{token: token} do
    {_, first} = launch("one", token, :trusted_dynamic)
    {_, second} = launch("two", token, :trusted_dynamic)

    start_supervised!(
      {Snakepit.Runtime,
       authority_id: "pools",
       workers: [first, second],
       pools: [
         [id: "cpu", workers: ["one"], max_active: 1, max_queue: 0],
         [id: "gpu", workers: ["two"], max_active: 1, max_queue: 8]
       ]}
    )

    cpu = Snakepit.pool("cpu", authority_id: "pools")
    gpu = Snakepit.pool("gpu", authority_id: "pools")

    assert %Outcome{
             status: :completed,
             value: %Snakepit.Core.Value.Extension{
               namespace: "python",
               name: "dict",
               value: [
                 ["value", 2],
                 ["kwargs", %Snakepit.Core.Value.Extension{name: "dict", value: []}]
               ]
             }
           } =
             SnakeBridge.call(ctx(cpu), "snakebridge_fixture", "echo", [2], %{})

    {:ok, scope} = Runtime.open_scope(ctx(cpu), "test-owner")
    scoped = ctx(cpu, scope)

    assert %Outcome{status: :completed, value: %Handle{} = handle} =
             SnakeBridge.RuntimeFixture.DynamicCounter.counter(scoped, [10], %{})

    {:ok, old, Snakepit.Pool} = Snakepit.Executor.resolve(cpu)
    assert %{max_queue: 0} = Snakepit.Pool.status(old)
    {:ok, sibling, Snakepit.Pool} = Snakepit.Executor.resolve(gpu)
    assert %{max_queue: 8} = Snakepit.Pool.status(sibling)
    monitor = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^old, :killed}

    await(fn ->
      case Snakepit.Executor.resolve(cpu) do
        {:ok, pid, _} -> pid != old
        _ -> false
      end
    end)

    assert Process.alive?(sibling)

    assert %Outcome{
             status: :completed,
             value: %Snakepit.Core.Value.Extension{
               namespace: "python",
               name: "dict",
               value: [
                 ["value", 3],
                 ["kwargs", %Snakepit.Core.Value.Extension{name: "dict", value: []}]
               ]
             }
           } =
             SnakeBridge.call(ctx(gpu), "snakebridge_fixture", "echo", [3], %{})

    assert %Outcome{status: :completed, value: 12} = SnakeBridge.RuntimeFixture.DynamicCounter.add(scoped, handle, [2], %{})
    assert %Outcome{status: :completed, error: nil} = Runtime.close_scope(scoped)
  end

  test "a different target implementation composes without changing generated bindings", %{
    token: token
  } do
    {_, worker} = launch("one", token)

    start_supervised!(
      {Snakepit.Runtime,
       authority_id: "custom",
       workers: [worker],
       pools: [[id: "explicit", workers: ["one"], implementation: DirectSelector]]}
    )

    target = Snakepit.pool("explicit", authority_id: "custom")
    assert {:ok, _, DirectSelector} = Snakepit.Executor.resolve(target)

    assert %Outcome{
             status: :completed,
             value: %Snakepit.Core.Value.Extension{
               namespace: "python",
               name: "dict",
               value: [
                 ["value", 12],
                 ["kwargs", %Snakepit.Core.Value.Extension{name: "dict", value: []}]
               ]
             }
           } =
             Generated.echo(ctx(target), [12], %{})
  end

  test "connection loss after dispatch is unknown while externally owned Python continues", %{
    token: token,
    root: root
  } do
    {server, worker} = launch("attached", token)
    original = Keyword.fetch!(worker, :binding_options)
    control = Path.join(root, "proxy-alive")
    proxy = start_supervised!({Server, Server.proxy(original[:endpoint], control)})
    proxy_ready = Server.ready(proxy)

    worker =
      Keyword.put(
        worker,
        :binding_options,
        Keyword.put(original, :endpoint, proxy_ready["endpoint"])
      )

    start_supervised!({Snakepit.Runtime, authority_id: "external", workers: [worker], pools: []})
    target = Snakepit.worker("attached", authority_id: "external")
    context = ctx(target)
    marker = Path.join(root, "dispatched")
    release = Path.join(root, "release")
    completed = Path.join(root, "completed")
    pending = Task.async(fn -> Generated.block(context, [marker, release, completed], %{}) end)
    await(fn -> File.exists?(marker) end)
    assert Jason.decode!(File.read!(marker))["trace_id"] == "fixture-trace"
    File.rm!(control)
    assert %Outcome{status: :unknown, trace: trace} = Task.await(pending, 10_000)
    assert trace.trace_id == "fixture-trace"
    {:ok, endpoint, _} = Snakepit.Executor.resolve(target)

    assert %{eligibility: :quarantined, ownership: :attached} =
             Snakepit.Worker.Endpoint.status(endpoint)

    assert Process.alive?(server)
    File.write!(release, "continue")
    await(fn -> File.exists?(completed) end)
  end

  test "replacement incarnation rejects the original handle", %{token: token} do
    {server, worker} = launch("replace", token, :trusted_dynamic)

    start_supervised!(
      {Snakepit.Runtime, authority_id: "replacement", workers: [worker], pools: []}
    )

    target = Snakepit.worker("replace", authority_id: "replacement")
    {:ok, old_scope} = Runtime.open_scope(ctx(target), "owner")

    assert %Outcome{value: %Handle{} = handle} =
             SnakeBridge.RuntimeFixture.DynamicCounter.counter(ctx(target, old_scope), [4], %{})

    # Stop only the test's external manager; the attached endpoint has no kill authority.
    :ok = Server.stop(server)
    # Renewal may already have observed the lost session before this new call.
    # Pre-dispatch detection rejects; loss during dispatch remains unknown.
    # The separate dispatch-barrier test asserts the latter deterministically.
    assert %Outcome{status: disconnected, error: error} = SnakeBridge.call(ctx(target), "snakebridge_fixture", "echo", [1], %{})
    assert disconnected in [:rejected, :unknown]
    refute is_nil(error)

    # A separate endpoint registration is a new authority epoch even if the logical worker name is reused.
    stop_supervised!(Snakepit.Runtime)
    stop_supervised("replace")
    {_, replacement} = launch("replace", token, :trusted_dynamic)

    start_supervised!(
      {Snakepit.Runtime, authority_id: "replacement", workers: [replacement], pools: []}
    )

    {:ok, new_scope} = Runtime.open_scope(ctx(target), "owner")
    assert old_scope.domain_epoch != new_scope.domain_epoch

    assert %Outcome{status: :rejected, error: %{code: :stale_handle}} =
             SnakeBridge.RuntimeFixture.DynamicCounter.add(ctx(target, new_scope), handle, [1], %{})
  end

  defp await(check, attempts \\ 500)
  defp await(_check, 0), do: flunk("integration barrier was not reached")

  defp await(check, attempts) do
    if check.(),
      do: :ok,
      else:
        (
          Process.sleep(10)
          await(check, attempts - 1)
        )
  end
end
