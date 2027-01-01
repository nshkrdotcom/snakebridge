defmodule SnakeBridge.Foundation.ReflectionHistory do
  @moduledoc false
  alias SnakeBridge.Foundation.ReflectionModel
  alias SnakeBridge.Qualification.{Command, Manifest}
  alias Snakepit.Core.{Handle, Principal, Value.Bytes, Value.Extension}

  def start(profile_name \\ "trusted_dynamic") do
    identities = Manifest.json!(Path.expand("generated/reflection/identities.json"))
    identity = Map.fetch!(identities, profile_name)

    {:ok, profile} =
      SnakeBridge.Launch.profile(
        identity["releases"],
        "python",
        identity["release_id"],
        identity["deployment_sha256"]
      )

    {:ok, resolved} = SnakeBridge.Launch.resolve(profile)

    true =
      resolved.binding_abi == "snakebridge.python/2" and resolved.access_profile == profile_name

    principal = apply(FixtureInstallation, :principal, [])
    id = "reflection-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)

    {:ok, pid} =
      SnakeBridge.Direct.start_link(
        id: id,
        profile: profile,
        principal: principal,
        custody: %{provider: Snakepit.Sub.Binding},
        admission_policy: policy(resolved, principal)
      )

    try do
      :ok = SnakeBridge.Direct.await_ready(pid, 10_000)
      {:ok, context} = SnakeBridge.Direct.context(pid)
      {pid, context}
    catch
      kind, reason ->
        cleanup = SnakeBridge.Direct.stop(pid)

        unless match?({:ok, %{cleanup: {:confirmed, _}}}, cleanup),
          do: IO.puts("reflection original cleanup unresolved")

        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  def policy(resolved, principal) do
    kind =
      Map.fetch!(
        %{"local_host" => :local_host, "authenticated" => :authenticated},
        principal["kind"]
      )

    expected = %Principal{
      kind: kind,
      subject: principal["subject"],
      tenant: principal["tenant"],
      delegation_id: principal["delegation_id"]
    }

    namespace =
      if resolved.access_profile == "trusted_dynamic",
        do: "snakebridge.python/2",
        else: "app.foundation/1"

    fn request, authority, access ->
      operation = access.dispatch

      allowed =
        operation.namespace == namespace or
          (resolved.access_profile == "trusted_dynamic" and
             operation.namespace == "snakepit.resource" and
             operation.name in ~w(open_scope close_scope release))

      if access.principal == expected and is_nil(operation.ref) and allowed do
        {:ok,
         %Snakepit.Core.Admission.Evidence{
           authority: authority,
           deployment_id: resolved.deployment,
           bindings: %{},
           isolation: :external,
           capabilities: resolved.handler["capabilities"]
         },
         %Snakepit.Core.Admission.Grant{
           authority: authority,
           deployment_id: resolved.deployment,
           request: request,
           access: access
         }}
      else
        {:error, Snakepit.Core.Error.new(:admission_denied)}
      end
    end
  end

  def check_context!(context, actions, seed, output, source_identity, python) do
    true = Path.type(output) == :absolute and not File.exists?(output)
    File.mkdir_p!(output)

    expected = ReflectionModel.run(actions)
    input = %{"schema" => "snakebridge.reflection.history/1", "actions" => actions}
    path = Manifest.write!(Path.join(output, "input.json"), input)
    oracle = Path.expand("fixtures/foundation/native_reflection.py")
    library = Path.expand("fixtures/python/reflection_fixture.py")
    native_path = Path.join(output, "native.json")

    command =
      Command.run(
        python,
        ["-I", "-B", oracle, "--library", library, "--input", path, "--output", native_path],
        File.cwd!(),
        30_000
      )

    File.write!(Path.join(output, "native.log"), command.output, [:exclusive])

    record = %{
      "schema" => "snakebridge.reflection.context-result/1",
      "seed" => seed,
      "source_identity" => source_identity,
      "input_sha256" => Manifest.hash(Manifest.bytes!(path)),
      "oracle_sha256" => Manifest.hash(Manifest.bytes!(oracle)),
      "foreign_source_sha256" => Manifest.hash(Manifest.bytes!(library)),
      "native_command" => Map.delete(command, :output),
      "expected" => expected,
      "session_ownership" => "original_caller_retains_session_and_cleanup"
    }

    Manifest.write!(Path.join(output, "native-command.json"), Map.delete(command, :output))

    try do
      true = command.status == "passed" and command.cleanup == "root_exit_observed"
      native = Manifest.json!(native_path)
      actual = execute(context, actions)

      state =
        if native == expected and actual == expected,
          do: "executed_passed",
          else: "executed_failed"

      result = Map.merge(record, %{"native" => native, "actual" => actual, "state" => state})

      Manifest.write!(
        Path.join(
          output,
          if(state == "executed_passed", do: "result.json", else: "failure.json")
        ),
        result
      )

      true = state == "executed_passed"
      result
    rescue
      error ->
        unless File.exists?(Path.join(output, "failure.json")),
          do:
            Manifest.write!(
              Path.join(output, "failure.json"),
              Map.merge(record, %{
                "state" => "executed_failed",
                "failure" => String.slice(Exception.message(error), 0, 512)
              })
            )

        reraise error, __STACKTRACE__
    end
  end

  def check!(actions, seed, output, source_identity) do
    expected = ReflectionModel.run(actions)
    input = %{"schema" => "snakebridge.reflection.history/1", "actions" => actions}
    digest = Manifest.hash(Manifest.canonical(input))

    directory =
      Path.join(
        output,
        "reflection-" <>
          digest <> "-" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
      )

    File.mkdir_p!(directory)

    path = Manifest.write!(Path.join(directory, "input.json"), input)
    native_path = Path.join(directory, "native.json")
    oracle = Path.expand("fixtures/foundation/native_reflection.py")
    library = Path.expand("fixtures/python/reflection_fixture.py")

    command =
      Command.run(
        Path.expand(apply(ContractPaths, :python, [])),
        ["-I", "-B", oracle, "--library", library, "--input", path, "--output", native_path],
        File.cwd!(),
        30_000
      )

    record = %{
      "schema" => "snakebridge.reflection.history-result/1",
      "seed" => seed,
      "input_sha256" => digest,
      "source_identity" => source_identity,
      "oracle_sha256" => Manifest.hash(Manifest.bytes!(oracle)),
      "foreign_source_sha256" => Manifest.hash(Manifest.bytes!(library)),
      "native_command" => Map.drop(command, [:output]),
      "input" => input,
      "expected" => expected
    }

    try do
      true = command.status == "passed" and command.cleanup == "root_exit_observed"
      native = Manifest.json!(native_path)
      {pid, context} = start()

      {actual, proof} =
        try do
          actual = execute(context, actions)
          {:ok, proof} = SnakeBridge.Direct.stop(pid)
          {:confirmed, containment} = proof.cleanup
          true = containment in [:strong, :group, :root]
          {actual, %{"cleanup" => "confirmed", "containment" => to_string(containment)}}
        after
          if Process.alive?(pid),
            do: {:ok, %{cleanup: {:confirmed, _}}} = SnakeBridge.Direct.stop(pid)
        end

      state =
        if native == expected and actual == expected,
          do: "executed_passed",
          else: "executed_failed"

      record =
        Map.merge(record, %{
          "native" => native,
          "actual" => actual,
          "native_cleanup" => proof,
          "state" => state
        })

      Manifest.write!(
        Path.join(
          directory,
          if(state == "executed_passed", do: "result.json", else: "failure.json")
        ),
        record
      )

      true = state == "executed_passed"
      :ok
    rescue
      error ->
        unless File.exists?(Path.join(directory, "failure.json")),
          do:
            Manifest.write!(
              Path.join(directory, "failure.json"),
              Map.merge(record, %{
                "state" => "executed_failed",
                "failure" => String.slice(Exception.message(error), 0, 512)
              })
            )

        reraise error, __STACKTRACE__
    end
  end

  def execute(context, actions) do
    {:ok, scope} = SnakeBridge.Runtime.open_scope(context, "reflection-owner")
    context = %{context | scope: scope}

    {observations, state} =
      Enum.map_reduce(
        actions,
        %{boxes: [], cursors: [], symbols: %{}, live: MapSet.new(), next: 0},
        fn action, state ->
          {next, observation} = step(context, action, state)
          {observation, next}
        end
      )

    count = MapSet.size(state.live)
    %{status: :completed, error: nil, value: before} = call(context, :call, ["stats"], [])
    %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(context)

    %{status: :completed, error: nil, value: after_} =
      call(%{context | scope: nil}, :call, ["stats"], [])

    for handle <- state.boxes,
        do: %{status: :rejected} = call(context, :attr, ["values"], [], [], handle)

    %{
      "schema" => "snakebridge.reflection.observation/1",
      "observations" => observations,
      "live_before_close" => count,
      "live_after_close" => 0,
      "native_stats_before" => before,
      "native_stats_after" => after_,
      "cleanup" => "complete"
    }
  end

  defp step(context, %{"kind" => kind, "values" => values}, state) when kind in ~w(box cursor) do
    path = if kind == "box", do: "Box", else: "Cursor"
    result = call(%{context | result_policy: :ref}, :construct, [path], [values])
    %{status: :completed, error: nil, value: %Handle{} = handle} = result

    next = %{
      state
      | symbols: Map.put(state.symbols, handle.id, state.next),
        next: state.next + 1,
        live: MapSet.put(state.live, handle.id)
    }

    next =
      if kind == "box",
        do: %{next | boxes: next.boxes ++ [handle]},
        else: %{next | cursors: next.cursors ++ [handle]}

    {next, observe(result)}
  end

  defp step(context, %{"kind" => "kwargs"} = action, state) do
    args = if action["omit"], do: [], else: [action["value"]]
    {state, observe(call(context, :call, ["echo"], args, action["pairs"]))}
  end

  defp step(context, %{"kind" => "rich", "name" => name}, state),
    do: {state, observe(call(context, :call, ["identity"], [rich(name)]))}

  defp step(context, %{"kind" => "error"}, state),
    do: {state, observe(call(context, :call, ["fail"], []))}

  defp step(context, %{"kind" => kind, "index" => index} = action, state) do
    table = if kind in ~w(next close_cursor), do: state.cursors, else: state.boxes
    handle = Enum.fetch!(table, rem(index, length(table)))

    if kind == "alias" do
      {%{state | boxes: state.boxes ++ [handle]},
       %{
         "status" => "completed",
         "error" => nil,
         "value" => %{"alias" => state.symbols[handle.id]}
       }}
    else
      result =
        case kind do
          "attr" ->
            call(context, :attr, ["values"], [], [], handle)

          "append" ->
            call(context, :method, ["append"], [action["value"]], [], handle)

          "stale" ->
            call(context, :attr, ["values"], [], [], %{handle | domain_epoch: "old-incarnation"})

          "release" ->
            SnakeBridge.Runtime.release(context, handle)

          "next" ->
            SnakeBridge.Runtime.next(context, handle)

          "close_cursor" ->
            SnakeBridge.Runtime.close_cursor(context, handle)
        end

      retired =
        result.status == :completed and is_nil(result.error) and
          (kind in ~w(release close_cursor) or
             (kind == "next" and result.value["state"] == "done"))

      next = if retired, do: %{state | live: MapSet.delete(state.live, handle.id)}, else: state
      {next, observe(result)}
    end
  end

  defp call(context, kind, path, args, kwargs \\ [], receiver \\ nil) do
    descriptor = %{abi: 2, kind: kind, path: path}

    descriptor =
      if receiver,
        do: Map.put(descriptor, :receiver, receiver),
        else: Map.put(descriptor, :module, "reflection_fixture")

    SnakeBridge.Runtime.invoke(context, descriptor, args, kwargs)
  end

  defp observe(result),
    do: %{
      "status" => to_string(result.status),
      "error" => if(result.error, do: to_string(result.error.code), else: nil),
      "value" => normalize(result.value)
    }

  defp normalize(%Handle{kind: kind}), do: %{"handle_kind" => kind}
  defp normalize(%Bytes{data: data}), do: %{"bytes_hex" => Base.encode16(data, case: :lower)}

  defp normalize(%Extension{namespace: "python", name: name, value: value}) do
    normalized = normalize(value)

    normalized =
      if name in ~w(set frozenset),
        do: Enum.sort_by(normalized, &Manifest.canonical/1),
        else: normalized

    %{"extension" => name, "value" => normalized}
  end

  defp normalize(value) when is_integer(value), do: %{"integer" => Integer.to_string(value)}
  defp normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)

  defp normalize(value) when is_map(value),
    do: Map.new(value, fn {key, v} -> {key, normalize(v)} end)

  defp normalize(value), do: value
  defp rich("bigint"), do: Integer.pow(10, 90) + 7
  defp rich("bytes"), do: %Bytes{data: <<0, 255>>}
  defp rich("tuple"), do: %Extension{namespace: "python", name: "tuple", value: [3, nil]}

  defp rich("dict"),
    do: %Extension{namespace: "python", name: "dict", value: [["z", 1], [7, "integer-key"]]}

  defp rich(name) when name in ~w(set frozenset),
    do: %Extension{namespace: "python", name: name, value: [2, 1]}

  defp rich("nan"), do: %Extension{namespace: "python", name: "float", value: "nan"}
end
