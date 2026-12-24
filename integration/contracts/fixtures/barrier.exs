# Local fault witnesses share the existing native process-handle and
# notification helpers. No listener, foreign polling or runtime test hook.
Code.require_file("../../../../sub/core/sub_core/test_support/signals.exs", __DIR__)

Code.require_file(
  "../../../../sub/integration/port_only/lib/sub_port_consumer/witness.ex",
  __DIR__
)

defmodule ContractBarrier do
  alias SubPortConsumer.Witness

  def start(pid, invoke, mode \\ "watch") do
    %{state: %{facts: %{os_pid: os_pid}, phase: :ready, active: nil}} = :sys.get_state(pid)
    true = is_integer(os_pid) and os_pid > 0

    identity =
      if mode == "kill" do
        {:ok, helper} = Sub.Transport.artifact()
        {helper, Witness.identity!(helper, os_pid)}
      end

    port = Witness.open(ContractPaths.startup_fixture(), [mode, to_string(os_pid)], 64)

    try do
      "ready" = Witness.line!(port, 5_000)

      if identity do
        {helper, original} = identity
        ^original = Witness.identity!(helper, os_pid)
      end

      %{state: %{facts: %{os_pid: ^os_pid}, stderr: offset, active: nil}} = :sys.get_state(pid)
      task = Task.async(invoke)

      :ok =
        SubTest.Signals.await(
          pid,
          fn ->
            case :sys.get_state(pid) do
              %{state: %{stderr: current, active: active}}
              when current == offset + 1 and not is_nil(active) ->
                {:ok, :ok}

              _ ->
                false
            end
          end,
          System.monotonic_time(:millisecond) + 5000
        )

      {task, port}
    rescue
      error ->
        Witness.close(port)
        reraise error, __STACKTRACE__
    end
  end

  def kill!(port), do: Witness.acknowledge!(port)

  def exited!(port) do
    try do
      "exited" = Witness.line!(port, 10_000)
      :ok = Witness.acknowledge!(port)
      :ok = Witness.exit!(port, 5_000)
    after
      Witness.close(port)
    end
  end
end
