defmodule SnakeBridge.Foundation.PublicConsumers do
  @moduledoc false
  alias SnakeBridge.{Direct, Runtime}
  alias Snakepit.Core.Value.Bytes

  def run do
    {:ok, _} = Application.ensure_all_started(:snakebridge)
    {:ok, _} = Application.ensure_all_started(:snakepit_sub)
    {:ok, _} = Application.ensure_all_started(:snakepit_pool)
    entries = for language <- ~w(python rust), member <- 1..2, do: {language, member}
    {observations, cleanup} = acquire(entries, [], fn opened ->
      by_language = Enum.group_by(opened, & &1.language)
      [python, _] = Map.fetch!(by_language, "python")
      [rust, _] = Map.fetch!(by_language, "rust")
      true = apply(PyExample, :digest, []) != apply(RustExample, :digest, [])
      # Both generated catalogs are alive in this VM. Cross-catalog dispatch
      # is an actual admission negative, not a detached type/model assertion.
      %{status: :rejected} = apply(PyExample, :sqrt_outcome, [rust.context, 9])
      %{status: :rejected} = apply(RustExample, :square_outcome, [python.context, 9])
      {:ok, 3.0} = apply(PyExample, :sqrt, [python.context, 9])
      {:ok, 81} = apply(RustExample, :square, [rust.context, 9])
      {:ok, 4.0} = apply(PyExample, :sqrt, [python.context, 16])
      {:ok, 16} = apply(RustExample, :square, [rust.context, 4])
      for {language, members} <- by_language do
        [first, second] = members
        apply(Live, :check, [language, first.context])
        apply(Live, :resources, [language, first.context])
        scoped_identity!(language, first.context, second.context)
        pool!(language, members)
      end
      %{"mixed_generated" => %{"languages" => ~w(python rust), "same_vm" => true,
          "same_session_calls" => 2, "cross_catalog_refusals" => 2},
        "pool_disabled" => Enum.map(opened, & &1.native),
        "two_catalogs" => [apply(PyExample, :digest, []), apply(RustExample, :digest, [])],
        "pool_selected" => Enum.map(by_language, fn {language, _} -> language end) |> Enum.sort()}
    end)
    %{"observations" => observations, "cleanup" => cleanup}
  end

  defp acquire([], opened, run), do: {run.(Enum.reverse(opened)), []}
  defp acquire([{language, member} | rest], opened, run) do
    profile = apply(Live, :profile, [language])
    {:error, %Snakepit.Core.Error{code: :unsupported_profile}} = SnakeBridge.start_link(profile: profile, pool: true)
    id = "consumer-#{language}-#{member}-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    options = apply(FixtureInstallation, :options, [[id: id, profile: profile, custody: %{provider: Snakepit.Sub.Binding}]])
    {:ok, pid} = SnakeBridge.start_link(options ++ [pool: false])
    try do
      :ok = SnakeBridge.await_ready(pid, 10_000)
      {:ok, context} = SnakeBridge.context(pid)
      %{state: %{facts: facts}, custody: %{original_handle: original}} = :sys.get_state(pid)
      {:ok, status} = Sub.status(original)
      true = status.freshness == :authoritative and status.pid == facts.os_pid
      true = status.id == original.id and status.incarnation == original.incarnation
      %{"selected" => true, "resources" => resources} = status.interaction
      # The former two-BEAM-process/one-Port assertion assumed merged SP2.
      # SP3 has physically distinct owners. Preserve the guarantee as exact
      # native per-workload allocation and original-identity cleanup instead.
      true = resources["engines"] == 1 and resources["retention_engines"] == 1
      true = resources["writers"] == 1 and resources["readers"] > 0
      true = Enum.all?(resources, fn {_, count} -> is_integer(count) and count >= 0 end)
      native = %{"id" => id, "original_session" => Base.encode16(original.id, case: :lower),
        "original_incarnation" => Base.encode16(original.incarnation, case: :lower),
        "pid" => facts.os_pid, "interaction" => status.interaction}
      entry = %{language: language, pid: pid, context: context, native: native}
      {value, receipts} = acquire(rest, [entry | opened], run)
      {:ok, %{cleanup: {:confirmed, scope}}} = SnakeBridge.stop(pid)
      {value, [%{"identity" => native, "cleanup" => "confirmed", "containment" => to_string(scope)} | receipts]}
    catch
      kind, reason ->
        result = SnakeBridge.stop(pid)
        unless match?({:ok, %{cleanup: {:confirmed, _}}}, result),
          do: IO.puts(JSON.encode!(%{schema: "snakebridge.consumer.unresolved/1", id: id, cleanup: "unresolved"}))
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp scoped_identity!(language, first, second) do
    api = if language == "python", do: PyExample, else: RustExample
    {:ok, scope} = Runtime.open_scope(first, "consumer-scope")
    first = %{first | scope: scope, result_policy: :ref}
    %{status: :completed, error: nil, value: handle} = apply(api, :retain_outcome, [first, %Bytes{data: <<0,255>>}])
    %{status: :rejected} = apply(api, :size_outcome, [second, handle])
    %{status: :completed, error: nil, value: 2} = apply(api, :size_outcome, [first, handle])
    %{status: :completed, error: nil} = Runtime.close_scope(first)
    %{status: :rejected} = apply(api, :size_outcome, [first, handle])
  end

  defp pool!(language, entries) do
    members = Enum.map(entries, fn entry -> {:ok, member} = Direct.member(entry.pid); member end)
    {:ok, pool} = Snakepit.Pool.start_link(members: members)
    try do
      {:ok, target, executor, options} = Snakepit.Pool.context(pool)
      {:ok, context} = SnakeBridge.context(target, executor: executor, executor_options: options)
      api = if language == "python", do: PyExample, else: RustExample
      %{status: :completed, error: nil, value: first} = apply(api, :pressure_outcome, [context, 0])
      %{status: :completed, error: nil, value: second} = apply(api, :pressure_outcome, [context, 0])
      true = is_integer(first) and is_integer(second) and first != second
      true = Enum.sort([first, second]) == Enum.sort(Enum.map(entries, & &1.native["pid"]))
      apply(Live, :check, [language, context])
      apply(Live, :resources, [language, context])
      %{active: 0, queued: 0} = Snakepit.Pool.status(pool)
    after
      GenServer.stop(pool)
    end
  end
end
