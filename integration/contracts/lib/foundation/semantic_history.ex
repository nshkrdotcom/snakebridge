defmodule SnakeBridge.Foundation.SemanticHistory do
  @moduledoc false
  alias SnakeBridge.Qualification.{Command, Manifest}
  alias SnakeBridge.Foundation.SemanticModel
  alias Snakepit.Core.{Handle, Value.Bytes}

  def check_context!(language, api, context, actions, seed, output, source_identity) do
    expected = SemanticModel.run(language, actions)
    input = %{"schema" => "snakebridge.semantic.history/1", "actions" => actions}
    identity = Manifest.hash(Manifest.canonical(input))
    File.mkdir_p!(output)

    input_path = Manifest.write!(Path.join(output, "input.json"), input)
    native_output = Path.join(output, "native.json")
    {executable, args, source} = native(language, input_path, native_output)
    command = Command.run(executable, args, File.cwd!(), 30_000)
    true = command.status == "passed" and command.cleanup == "root_exit_observed"
    native = Manifest.json!(native_output)
    actual = execute_scope(api, language, context, actions)

    record = %{
      "schema" => "snakebridge.semantic.context-result/1",
      "seed" => seed,
      "input_sha256" => identity,
      "source_identity" => source_identity,
      "oracle_sha256" => Manifest.hash(Manifest.bytes!(source)),
      "command" => Map.drop(command, [:output]),
      "native" => native,
      "expected" => expected,
      "actual" => actual,
      "state" =>
        if(actual == expected and native == expected,
          do: "executed_passed",
          else: "executed_failed"
        )
    }

    Manifest.write!(Path.join(output, "result.json"), record)
    true = record["state"] == "executed_passed"
    record
  end

  def check!(language, actions, seed, output, source_identity) do
    expected = SemanticModel.run(language, actions)
    input = %{"schema" => "snakebridge.semantic.history/1", "actions" => actions}
    identity = Manifest.hash(Manifest.canonical(input))

    root =
      Path.join(
        output,
        language <>
          "-" <> identity <> "-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
      )

    File.mkdir_p!(root)

    input_path = Manifest.write!(Path.join(root, "input.json"), input)
    native_output = Path.join(root, "native.json")
    {executable, args, oracle_source} = native(language, input_path, native_output)
    receipt = Command.run(executable, args, File.cwd!(), 30_000)

    record = %{
      "schema" => "snakebridge.semantic.history-result/1",
      "seed" => seed,
      "language" => language,
      "input_sha256" => identity,
      "input" => input,
      "source_identity" => source_identity,
      "model_sha256" => Manifest.hash(Manifest.bytes!(Path.expand("semantic_model.ex", __DIR__))),
      "oracle_sha256" => Manifest.hash(Manifest.bytes!(oracle_source)),
      "native_command" => Map.drop(receipt, [:output]),
      "expected" => expected
    }

    try do
      true = receipt.status == "passed" and receipt.cleanup == "root_exit_observed"
      native = Manifest.json!(native_output)
      true = native == expected
      {actual, custody} = execute(language, actions)

      record =
        record
        |> Map.put("actual", actual)
        |> Map.put("native", native)
        |> Map.put("custody", custody)

      if actual != expected do
        Manifest.write!(
          Path.join(root, "failure.json"),
          Map.put(record, "state", "executed_failed")
        )

        raise ArgumentError,
              "real guest semantics differ from independent native/model observation"
      end

      Manifest.write!(Path.join(root, "result.json"), Map.put(record, "state", "executed_passed"))
      :ok
    rescue
      error ->
        # StreamData invokes this again while shrinking. Every first/minimized
        # failing candidate and its original seed remains a distinct receipt.
        unless File.exists?(Path.join(root, "failure.json")),
          do:
            Manifest.write!(
              Path.join(root, "failure.json"),
              Map.merge(record, %{
                "state" => "executed_failed",
                "failure" => Exception.message(error) |> String.slice(0, 512)
              })
            )

        reraise error, __STACKTRACE__
    end
  end

  defp native("python", input, output) do
    source = Path.expand("fixtures/foundation/native_semantic.py")

    {Path.expand(apply(ContractPaths, :python, [])),
     ["-I", "-B", source, "--input", input, "--output", output], source}
  end

  defp native("rust", input, output) do
    {Path.expand(apply(ContractPaths, :semantic_oracle, [])),
     ["--input", input, "--output", output], Path.expand("fixtures/semantic-native/src/main.rs")}
  end

  defp execute(language, actions) do
    api = if language == "python", do: PyExample, else: RustExample
    id = "semantic-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    {pid, context} = apply(Live, :start, [language, id])

    with_cleanup(pid, fn -> execute_scope(api, language, context, actions) end)
  end

  def with_cleanup(pid, action) do
    action.()
  catch
    kind, reason ->
      SnakeBridge.Direct.stop(pid)
      :erlang.raise(kind, reason, __STACKTRACE__)
  else
    actual ->
      {:ok, %{cleanup: {:confirmed, scope}}} = SnakeBridge.Direct.stop(pid)
      true = scope in [:group, :root, :strong]
      {actual, %{"containment" => to_string(scope), "cleanup" => "confirmed"}}
  end

  defp execute_scope(api, language, context, actions) do
    {:ok, scope} = SnakeBridge.Runtime.open_scope(context, "semantic-owner")
    context = %{context | scope: scope}

    try do
      {observations, state} =
        Enum.map_reduce(
          actions,
          %{aliases: [], symbols: %{}, live: MapSet.new(), next: 0},
          fn action, state ->
            {next, observation} = step(api, language, context, action, state)
            {observation, next}
          end
        )

      count = MapSet.size(state.live)
      %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(context)

      for handle <- state.aliases do
        %{status: :rejected} = apply(api, :size_outcome, [context, handle])
      end

      %{
        "schema" => "snakebridge.semantic.observation/1",
        "language" => language,
        "observations" => observations,
        "live_before_close" => count,
        "live_after_close" => 0,
        "cleanup" => "complete"
      }
    rescue
      error ->
        # Scope closure is bounded by the original session owner. Failure leaves
        # its debt in that owner; a diagnostic cannot certify finalization.
        _ = SnakeBridge.Runtime.close_scope(context)
        reraise error, __STACKTRACE__
    end
  end

  defp step(api, _, context, %{"kind" => "retain", "bytes_hex" => hex}, state) do
    result =
      apply(api, :retain_outcome, [context, %Bytes{data: Base.decode16!(hex, case: :lower)}])

    %{status: :completed, error: nil, value: %Handle{} = handle} = result
    false = MapSet.member?(state.live, handle.id)

    next = %{
      state
      | aliases: state.aliases ++ [handle],
        symbols: Map.put(state.symbols, handle.id, state.next),
        live: MapSet.put(state.live, handle.id),
        next: state.next + 1
    }

    {next, observation(result)}
  end

  defp step(api, language, context, %{"kind" => "sort", "values" => values}, state) do
    function = if language == "python", do: :sort_outcome, else: :order_outcome
    {state, observation(apply(api, function, [context, values]))}
  end

  defp step(api, language, context, %{"kind" => "error"}, state) do
    {function, value} =
      if language == "python", do: {:sqrt_outcome, -1}, else: {:square_outcome, 1_099_511_627_776}

    {state, observation(apply(api, function, [context, value]))}
  end

  defp step(api, _, context, %{"kind" => kind, "index" => index}, state)
       when kind in ~w(size release stale alias) do
    handle = Enum.fetch!(state.aliases, rem(index, length(state.aliases)))

    case kind do
      "alias" ->
        {%{state | aliases: state.aliases ++ [handle]},
         %{
           "status" => "completed",
           "error" => nil,
           "value" => %{"alias" => Map.fetch!(state.symbols, handle.id)}
         }}

      "size" ->
        {state, observation(apply(api, :size_outcome, [context, handle]))}

      "stale" ->
        {state,
         observation(
           apply(api, :size_outcome, [context, %{handle | domain_epoch: "different-incarnation"}])
         )}

      "release" ->
        result = SnakeBridge.Runtime.release(context, handle)

        next =
          if result.status == :completed and is_nil(result.error),
            do: %{state | live: MapSet.delete(state.live, handle.id)},
            else: state

        {next, observation(result)}
    end
  end

  defp observation(result) do
    value =
      case result.value do
        %Handle{kind: kind} -> %{"handle_kind" => kind}
        value -> value
      end

    error =
      case result.error do
        nil ->
          nil

        error ->
          code = to_string(error.code)

          if result.status == :rejected,
            do: %{"code" => code},
            else: %{"code" => code, "message" => error.message}
      end

    %{"status" => to_string(result.status), "value" => value, "error" => error}
  end
end
