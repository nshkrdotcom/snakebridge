defmodule SnakeBridge.DiagnosticsHistoriesTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Snakepit.Core.{Admission, Error, Operation, Outcome, Principal, Request, Trace}
  alias Snakepit.Worker.{Endpoint, Observation}
  alias SnakeBridge.Qualification.Command
  @moduletag timeout: 60_000

  defmodule Binding do
    @behaviour Snakepit.Core.Binding
    def connect(options), do: {:ok, options, %{worker_id: options[:id],
      incarnation_id: options[:id] <> "-incarnation", capabilities: %{"serial" => true,
        "resources" => false, "capability_schema" => "snakepit.capabilities/1",
        "operations" => %{"diagnostic.fixture" => true}}}}
    def execute(options, request) do
      send(options[:observer], {:entered, self(), request.request_id})
      case request.operation.name do
        "raise" -> raise options[:sentinel]
        "hold" -> receive do :complete -> Outcome.completed(request, "original") end
        "copy" -> Outcome.completed(request, request.operation.payload)
      end
    end
    def disconnect(options), do: (send(options[:observer], {:disconnected, self()}); :ok)
  end

  defp endpoint(id, extra \\ []) do
    options = [id: id, authority_id: "diagnostic-fixture", binding: Binding,
      binding_options: [id: id, observer: self(), sentinel: sentinel()],
      admission_mode: :trusted_dynamic, admission_policy: &policy/3] ++ extra
    start_supervised!({Endpoint, options}, id: id)
  end

  defp policy(request, authority, access) do
    if access.principal == Principal.local() and access.dispatch.namespace == "diagnostic.fixture" do
      {:ok, %Admission.Evidence{authority: authority, deployment_id: "diagnostic-fixture",
        bindings: %{}, isolation: :external},
        %Admission.Grant{authority: authority, deployment_id: "diagnostic-fixture", request: request, access: access}}
    else
      {:error, Error.new(:admission_denied)}
    end
  end

  defp request(id, name, payload \\ nil), do: %Request{request_id: id,
    attempt_id: id <> "-attempt", budget_ms: 10_000,
    operation: %Operation{namespace: "diagnostic.fixture", name: name, payload: payload},
    trace: %Trace{trace_id: "diagnostic-trace", span_id: id}}
  defp sentinel, do: "private-launch-secret-key-path-payload-" <> String.duplicate("s", 512)

  @tag foundation_witness: "Q28.redaction"
  test "real native failure and raised binding failure do not escape through default logs or diagnostic metadata" do
    parent = self()
    private = sentinel()
    sink = fn event, measurements, metadata -> send(parent, {:diagnostic, event, measurements, metadata}) end
    endpoint = endpoint("redaction", telemetry_sink: sink)
    diagnostic = :sys.get_state(endpoint).telemetry_sink
    before = Observation.snapshot(diagnostic)
    :ok = Observation.emit(diagnostic, [:snakepit, :attempt, :evidence], %{},
      %{request_id: "correlation", launch_secret: private, key_path: private, payload: private})
    assert Observation.snapshot(diagnostic).accepted == before.accepted
    directory = Path.join(System.tmp_dir!(), "bridge-diagnostic-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower))
    File.mkdir!(directory)
    Command.audit_root!(directory)
    python = System.fetch_env!("SNAKEBRIDGE_TOOL_PYTHON")
    log = capture_log(fn ->
      native = Command.run(python, ["-I", "-B", "-c", "import sys; raise RuntimeError(sys.argv[1])", private],
        directory, 10_000, 8192)
      assert native.status == "failed" and native.exit_code != 0
      assert native.root_exit_observed and native.output_complete and native.owner_down_observed
      # Private native stderr is retained only in this explicit command audit;
      # it is never emitted as a default product diagnostic.
      assert String.contains?(native.output, private)
      result = Endpoint.invoke(endpoint, request("private-error", "raise", private))
      assert result.status == :unknown
      assert result.error.code == :binding_failed
      refute String.contains?(inspect(result), private)
      assert result.request_id == "private-error" and result.attempt_id == "private-error-attempt"
      status = :sys.get_status(endpoint)
      refute String.contains?(inspect(status), private)
      :ok = Logger.flush()
    end)
    refute String.contains?(log, private)
    refute String.contains?(log, "RuntimeError")
    assert byte_size(log) <= 8192
    # The failed operation remains unavailable; observing or dropping its
    # diagnostics cannot manufacture a new admissible execution.
    assert Endpoint.invoke(endpoint, request("after-private-error", "copy", "new")).status == :rejected
    refute_receive {:entered, _, "after-private-error"}, 0
    retain("redaction", %{private_sentinel_sha256: hash(private), default_log_bytes: byte_size(log),
      diagnostic: Observation.snapshot(diagnostic), endpoint: inspect(endpoint),
      execution_status: "unknown", code: "binding_failed", replacement: "refused"})
  end

  @tag foundation_witness: "Q28.nonauthority"
  test "blocked and expired diagnostic owners do not grant authority, release live work or block an independent sibling" do
    parent = self()
    sink = fn event, _, metadata ->
      send(parent, {:diagnostic_entered, self(), event, metadata})
      receive do :release_diagnostic -> raise "bounded diagnostic failure" end
    end
    {preparer, preparer_monitor} = spawn_monitor(fn ->
      lane = Observation.prepare(sink)
      send(parent, {:prepared, lane})
      receive do :stop_preparer -> :ok end
    end)
    assert_receive {:prepared, lane}, 5000
    endpoint = endpoint("held", telemetry_sink: lane)
    sibling = endpoint("healthy")
    # Ready publication or this explicit event owns the one diagnostic slot.
    Observation.emit(lane, [:snakepit, :endpoint, :eligibility], %{}, %{worker_id: "held"})
    assert_receive {:diagnostic_entered, diagnostic_worker, _, _}, 5000
    call = Task.async(fn -> Endpoint.invoke(endpoint, request("held-call", "hold")) end)
    assert_receive {:entered, foreign_owner, "held-call"}, 5000
    foreign_monitor = Process.monitor(foreign_owner)
    for _ <- 1..128, do: Observation.emit(lane, [:snakepit, :attempt, :evidence], %{}, %{request_id: "dropped"})
    assert %{capacity: 1, workers: 1, outstanding: 1, completed: 0, dropped: dropped} = Observation.snapshot(lane)
    assert dropped >= 128
    assert Endpoint.status(endpoint).active != nil
    assert %Outcome{status: :completed, value: "sibling"} = Endpoint.invoke(sibling, request("sibling-call", "copy", "sibling"))
    assert Process.alive?(foreign_owner) and Process.alive?(diagnostic_worker)
    send(preparer, :stop_preparer)
    assert_receive {:DOWN, ^preparer_monitor, :process, ^preparer, :normal}, 5000
    assert Process.alive?(diagnostic_worker)
    assert Endpoint.status(endpoint).active != nil
    assert Endpoint.invoke(endpoint, request("replacement", "copy", nil)).status == :rejected
    refute_receive {:entered, _, "replacement"}, 0
    diagnostic_monitor = Process.monitor(diagnostic_worker)
    send(diagnostic_worker, :release_diagnostic)
    assert_receive {:DOWN, ^diagnostic_monitor, :process, ^diagnostic_worker, :normal}, 5000
    assert Observation.snapshot(lane).outstanding == 1
    assert Process.alive?(foreign_owner)
    # Only the actual execution worker return can settle the original call.
    send(foreign_owner, :complete)
    assert %Outcome{status: :completed, value: "original"} = Task.await(call, 5000)
    assert_receive {:DOWN, ^foreign_monitor, :process, ^foreign_owner, :normal}, 5000
    assert %Outcome{status: :completed, value: "later"} = Endpoint.invoke(endpoint, request("later-call", "copy", "later"))
    retain("nonauthority", %{diagnostic: Observation.snapshot(lane), dropped_before_release: dropped,
      original_worker: inspect(foreign_owner), original_diagnostic_worker: inspect(diagnostic_worker),
      sibling_completed_before_release: true, original_result: "completed_after_actual_return"})
  end

  @tag foundation_witness: "Q28.bounded_subscribers"
  test "64 actual subscriber owners share a bounded inlet and actual monitor release restores exactly one slot" do
    endpoint = endpoint("subscribers")
    parent = self()
    subscribers = for _ <- 1..64 do
      spawn(fn -> receive do :stop -> send(parent, {:subscriber_stopped, self()}) end end)
    end
    on_exit(fn -> Enum.each(subscribers, &send(&1, :stop)) end)
    tokens = for pid <- subscribers do
      assert {:ok, token, ^endpoint, _} = Endpoint.subscribe(endpoint, pid)
      assert {:ok, ^token, ^endpoint, _} = Endpoint.subscribe(endpoint, pid)
      {pid, token}
    end
    assert map_size(:sys.get_state(endpoint).subscribers) == 64
    assert {:error, %Error{code: :observer_limit}} = Endpoint.subscribe(endpoint, self())
    [{retired, retired_token} | _] = tokens
    observed = make_ref()
    trace = fn recipient, event, _ ->
      case event do
        {:noreply, %{subscribers: slots}} ->
          if not Map.has_key?(slots, retired_token), do: send(recipient, observed)
        _ -> :ok
      end
      recipient
    end
    :ok = :sys.install(endpoint, {trace, self()})
    monitor = Process.monitor(retired)
    send(retired, :stop)
    assert_receive {:DOWN, ^monitor, :process, ^retired, :normal}, 5000
    assert_receive ^observed, 5000
    :ok = :sys.remove(endpoint, trace)
    assert {:ok, replacement, ^endpoint, _} = Endpoint.subscribe(endpoint, self())
    assert map_size(:sys.get_state(endpoint).subscribers) == 64
    assert replacement != retired_token
    for {_pid, token} <- tokens, do: :ok = Endpoint.unsubscribe(endpoint, token)
    :ok = Endpoint.unsubscribe(endpoint, replacement)
    assert :sys.get_state(endpoint).subscribers == %{}

    # Suspend only this fixture's endpoint to hold the actual owner-issued
    # observer wakes. No test timer or fabricated DOWN makes room in a cell.
    :ok = :sys.suspend(endpoint)
    {_, inbox} = Process.info(endpoint, {:dictionary, {Endpoint, :observers}})
    refs = for _ <- 1..64 do
      ref = :erlang.alias([:reply])
      assert :accepted == Snakepit.Inbox.try_post(inbox, {ref, {:subscribe, self()}})
      ref
    end
    assert :busy == Snakepit.Inbox.try_post(inbox, {make_ref(), {:subscribe, self()}})
    assert {:messages, messages} = Process.info(endpoint, :messages)
    assert length(messages) == 64
    assert Enum.all?(messages, &match?({:inbox, _, _}, &1))
    :ok = :sys.resume(endpoint)
    for ref <- refs do
      assert_receive {[:alias | ^ref], {:ok, token, ^endpoint, _}}, 5000
      :ok = Endpoint.unsubscribe(endpoint, token)
    end
    assert :sys.get_state(endpoint).subscribers == %{}
    retain("bounded-subscribers", %{subscriber_capacity: 64, inlet_capacity: 64,
      accepted_wakes: length(messages), subscriber_after_cleanup: 0,
      original_retired_subscriber: inspect(retired), replacement_after_actual_down: true})
  end

  defp retain(name, observations) do
    if output = System.get_env("SNAKEBRIDGE_FOUNDATION_OUTPUT") do
      SnakeBridge.Qualification.Manifest.write!(Path.join(output, "diagnostics-" <> name <> ".json"),
        %{schema: "snakebridge.diagnostics.history/1", state: "executed_passed", history: name,
          seed: ExUnit.configuration()[:seed], observations: observations,
          source_identity: SnakeBridge.Foundation.Source.current_identities!()})
    end
  end
  defp hash(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)
end
