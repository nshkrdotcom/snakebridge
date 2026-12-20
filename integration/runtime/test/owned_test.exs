defmodule SnakeBridge.OwnedRuntimeFixtureTest do
  use ExUnit.Case, async: true
  alias Snakepit.Core.{Handle, Outcome}
  alias Snakepit.Worker.{Lifecycle, Systemd}
  @moduletag :systemd
  @moduletag timeout: 90_000
  @compile {:no_warn_undefined, SnakeFixture.Generated}
  @fixtures Path.expand("../fixtures", __DIR__)

  setup_all do
    config = Application.fetch_env!(:snakebridge_runtime_fixture, :owned)
    assert Keyword.fetch!(config, :allow_systemd) == true
    user = Keyword.fetch!(config, :user)
    {current_uid, 0} = System.cmd("id", ["-u"])
    {service_uid, 0} = System.cmd("id", ["-u", "--", user])

    assert String.trim(current_uid) == String.trim(service_uid),
           "The fixture service user must have the invoking user's UID to read its private token and working directory"

    %{user: user, python: Keyword.fetch!(config, :python)}
  end

  test "the actual owned composition launches, calls and proves containment reclaimed", %{
    user: user,
    python: python
  } do
    unique = Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    root = Path.join(System.tmp_dir!(), "snakebridge-owned-" <> unique)
    File.mkdir_p!(root)
    File.chmod!(root, 0o700)
    token = Path.join(root, "token")
    File.write!(token, Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false))
    File.chmod!(token, 0o600)
    record_dir = Path.join(root, "custody")

    provider_options = [
      record_dir: record_dir,
      stop_timeout_ms: 5000,
      reconcile_timeout_ms: 20_000
    ]

    # The directory is private to this fixture. Keep its durable records if
    # cleanup cannot prove the contained workload gone; never erase evidence.
    on_exit(fn ->
      assert :ok = Systemd.reconcile(provider_options)
      File.rm_rf!(root)
    end)

    endpoint = "127.0.0.1:" <> Integer.to_string(free_loopback_port())

    {:ok, profile} =
      SnakeBridge.Guest.profile(
        worker_id: "owned",
        listen: endpoint,
        token_file: token,
        python: python,
        trust_profile: :trusted_dynamic,
        insecure_loopback: true,
        module_roots: [@fixtures]
      )

    command = [Keyword.fetch!(profile, :command) | Keyword.fetch!(profile, :args)]

    intent = %{
      id: "snakebridge-fixture-" <> unique,
      user: user,
      command: command,
      working_directory: root,
      memory_max_bytes: 1_073_741_824,
      max_tasks: 64
    }

    start_supervised!(
      {Snakepit.Runtime,
       name: __MODULE__.Host, registry: __MODULE__.Registry,
       authority_id: "owned-fixture",
       pools: [],
       lifecycle_stores: [
         [id: "fixture-custody", provider: Systemd, provider_options: provider_options]
       ],
       workers: [
         [
           id: "owned",
           admission_mode: :trusted_dynamic,
           admission_policy: fn request, authority ->
             bindings = SnakeFixture.Generated.__snakebridge_bindings__()
             {:ok,
              %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: "owned", isolation: :external, bindings: bindings},
              %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: "owned", request: request, binding_id: bindings[request.operation.ref]}}
           end,
           binding: Snakepit.GRPC.Binding,
           binding_options: [
             endpoint: endpoint,
             worker_id: "owned",
             token_file: token,
             insecure_loopback: true,
             connect_timeout_ms: 10_000
           ],
           lifecycle: [store: "fixture-custody", intent: intent]
         ]
       ]}
    )

    target = Snakepit.worker("owned", authority_id: "owned-fixture")

    {:ok, context} =
      SnakeBridge.context(target,
        executor_options: [runtime: Snakepit.Runtime.ref(authority_id: "owned-fixture", registry: __MODULE__.Registry)],
        budget_ms: 5000,
        trace: Snakepit.trace(trace_id: "owned-origin", span_id: "owned-call")
      )

    assert %Outcome{status: :completed, value: %Snakepit.Core.Value.Extension{namespace: "python", name: "dict", value: [["value", 17], ["kwargs", %Snakepit.Core.Value.Extension{name: "dict", value: []}]]}} =
             SnakeBridge.call(context, "snakebridge_fixture", "echo", [17], %{})

    {:ok, scope} = SnakeBridge.open_scope(context, "owned-test-owner")
    {:ok, scoped} = SnakeBridge.Context.with_scope(context, scope)

    assert %Outcome{status: :completed, value: %Handle{} = handle} =
             SnakeBridge.RuntimeFixture.DynamicCounter.counter(scoped, [10], %{})

    assert %Outcome{status: :completed, value: 15} = SnakeBridge.RuntimeFixture.DynamicCounter.add(scoped, handle, [5], %{})
    assert %Outcome{status: :completed, error: nil} = SnakeBridge.close_scope(scoped)

    [{custodian, Lifecycle}] =
      Registry.lookup(__MODULE__.Registry, {"owned-fixture", :custodian, "owned"})

    assert %{phase: :running, capacity_owned: true} = Lifecycle.status(custodian)
    assert {:ok, {:present, _receipt}} = Systemd.inspect(intent, provider_options)
    [{worker, _}] = Registry.lookup(__MODULE__.Registry, {"owned-fixture", :worker, "owned"})
    assert :ok = Snakepit.Worker.Endpoint.drain(worker, scope_policy: :wait)
    await(fn -> match?(%{phase: :gone, capacity_owned: false}, Lifecycle.status(custodian)) end)
    assert {:ok, []} = Systemd.inventory(provider_options)
    stop_supervised!(__MODULE__.Host)
  end

  defp free_loopback_port do
    # This selects a fixture address, not a readiness receipt. Binding.connect
    # performs bounded authenticated readiness after the Systemd launch.
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1}, active: false)
    {:ok, {{127, 0, 0, 1}, port}} = :inet.sockname(socket)
    :ok = :gen_tcp.close(socket)
    port
  end

  defp await(check, attempts \\ 1000)
  defp await(_check, 0), do: flunk("owned workload reclamation did not establish gone")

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
