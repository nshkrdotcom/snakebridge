defmodule SnakeBridge.Foundation.Formatter do
  @moduledoc false
  use GenServer
  def init(_), do: {:ok, %{tests: [], started: System.monotonic_time(:millisecond)}}
  def handle_cast({:test_finished, test}, state) do
    status = cond do
      is_nil(test.state) -> "passed"
      match?({:skipped, _}, test.state) -> "skipped"
      match?({:excluded, _}, test.state) -> "excluded"
      true -> "failed"
    end
    row = %{"module" => inspect(test.module), "name" => to_string(test.name),
      "file" => Path.expand(test.tags.file), "line" => test.tags.line,
      "status" => status, "witness" => test.tags[:foundation_witness]}
    {:noreply, %{state | tests: [row | state.tests]}}
  end
  def handle_cast({:suite_finished, _}, state) do
    record = %{"schema" => "snakebridge.foundation.exunit/1", "seed" => ExUnit.configuration()[:seed],
      "tests" => Enum.reverse(state.tests), "started_monotonic_ms" => state.started,
      "finished_monotonic_ms" => System.monotonic_time(:millisecond)}
    path = System.fetch_env!("SNAKEBRIDGE_FOUNDATION_ASSERTIONS")
    File.open!(path, [:write, :binary, :exclusive], fn io ->
      :ok = IO.binwrite(io, JSON.encode!(record)); :ok = :file.sync(io)
    end)
    {:noreply, state}
  end
  def handle_cast(_, state), do: {:noreply, state}
end
