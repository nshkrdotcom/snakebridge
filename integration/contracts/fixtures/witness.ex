defmodule ContractWitness do
  @moduledoc false

  def same_object?(fixture, left, right) do
    true = Path.type(left) == :absolute and Path.type(right) == :absolute
    port = open(fixture, ["same-object", left, right, "--await-receipt"], 64)

    try do
      result = line!(port, 5_000)
      true = result in ["same", "different"]
      acknowledge!(port)
      exit!(port, 5_000)
      result == "same"
    after
      close(port)
    end
  end

  def identity!(helper, pid) do
    pid = to_string(pid)
    true = Regex.match?(~r/\A[1-9][0-9]*\z/, pid)
    port = open(helper, ["vm-identity", pid, "--await-receipt"], 256)

    try do
      identity = line!(port, 5_000)
      true = Regex.match?(~r/\A(?:[0-9]+|[0-9a-f-]+:[0-9]+)\z/, identity)
      acknowledge!(port)
      exit!(port, 5_000)
      identity
    after
      close(port)
    end
  end

  def open(exe, args, limit) do
    Port.open({:spawn_executable, Path.expand(exe)}, [
      :binary,
      :hide,
      :use_stdio,
      :exit_status,
      {:line, limit},
      {:args, args}
    ])
  end

  def line!(port, timeout) do
    receive do
      {^port, {:data, {:eol, line}}} -> String.trim_trailing(line, "\r")
      {^port, other} -> raise "unexpected native witness response: #{inspect(other)}"
    after
      timeout -> raise "native witness response timed out"
    end
  end

  def acknowledge!(port) do
    true = Port.command(port, <<1>>, [:nosuspend])
    :ok
  end

  def exit!(port, timeout) do
    receive do
      {^port, {:exit_status, 0}} -> :ok
      {^port, other} -> raise "native witness did not exit successfully: #{inspect(other)}"
    after
      timeout -> raise "native witness exit timed out"
    end
  end

  def close(port) do
    if Port.info(port), do: Port.close(port)
    :ok
  rescue
    ArgumentError -> :ok
  end
end
