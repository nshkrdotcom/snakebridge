defmodule SnakeBridge.Observer.NativeOwnership do
  @moduledoc false

  # Called by Command.machine! inside its charged worker, before the helper's
  # original resources may retire. A process exit is not a nested-child receipt.
  def verify!(path, pid, tools, timeout) do
    %{type: :regular, size: size} = File.lstat!(path)
    true = size in 1..1_048_576
    bytes = File.open!(path, [:read, :binary], fn io -> IO.binread(io, 1_048_577) end)
    true = is_binary(bytes) and byte_size(bytes) == size
    {record, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
      object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
      object_finish: fn object, acc -> {object, acc} end})
    exact!(record, ~w(schema owner_pid original_timeout_ms state logical_success capacity commands tools))
    true = record["schema"] == "snakebridge.observer.native-owner/1"
    true = record["owner_pid"] == pid and is_integer(pid) and pid > 0
    true = record["original_timeout_ms"] == timeout and record["capacity"] == 4
    true = record["state"] == "retired" and is_boolean(record["logical_success"])
    true = record["tools"] == Map.new(tools, fn {name, tool} -> {name, tool["sha256"]} end)
    commands = record["commands"]
    true = is_list(commands) and length(commands) <= 128
    for {command, index} <- Enum.with_index(commands) do
      exact!(command, ~w(ordinal executable executable_sha256 executable_identity_verified argv_sha256 worker_joined retired descendant_cessation state os_pid root_exit_observed exit_code stdout stderr scope target native_scope clock))
      true = command["ordinal"] == index and command["worker_joined"] == true
      true = command["retired"] == true
      true = command["executable_identity_verified"] == true
      true = command["executable_sha256"] in Enum.map(tools, fn {_, tool} -> tool["sha256"] end)
      if native = command["native_scope"] do
        exact!(native, ~w(input result ownership helper))
        for pin <- ~w(input result ownership) do
          exact!(native[pin], ~w(path sha256))
          true = is_binary(native[pin]["path"]) and Path.type(native[pin]["path"]) == :absolute
          digest!(native[pin]["sha256"])
        end
        original!(native["helper"])
        original!(command["clock"])
        true = command["clock"]["state"] == "exited" and command["clock"]["exit_code"] == 0
        verified = SnakeBridge.Observer.NativeScope.verify!(native["input"]["path"], native["input"]["sha256"], native["helper"]["os_pid"])
        true = native["result"]["path"] == verified.input["receipt"] and native["result"]["sha256"] == verified.receipt_sha256
        true = native["ownership"] == verified.result["ownership"]
        true = same_pin?(verified.input["python"], tools["python"]) and verified.input["timeout_ms"] == timeout
        selected = Enum.find_value(~w(cargo rustc rustdoc), fn name ->
          if same_pin?(tools[name], verified.input["executable"]), do: tools[name]
        end)
        true = not is_nil(selected)
        case verified.ownership["commands"] do
          [owned] ->
            fields = ~w(executable executable_sha256 argv_sha256 os_pid state root_exit_observed exit_code stdout stderr scope target retired)
            true = Map.take(command, fields) == Map.take(owned, fields)
          [] ->
            not_acquired!(command)
            true = command["argv_sha256"] == SnakeBridge.Observer.NativeScope.argv_sha256(
              [verified.input["executable"]["path"] | verified.input["args"]])
        end
      else
        not_acquired!(command)
        true = is_nil(command["argv_sha256"])
        if clock = command["clock"], do: original!(clock)
      end
      true = command["descendant_cessation"] == if(is_nil(command["os_pid"]), do: "not_acquired", else: "original_scope_observed")
    end
    :ok
  end

  defp same_pin?(left, right) do
    exact!(left, ~w(path sha256))
    exact!(right, ~w(path sha256))
    digest!(left["sha256"])
    digest!(right["sha256"])
    left["sha256"] == right["sha256"] and
      SnakeBridge.Observer.PythonImage.route_key!(left["path"]) ==
        SnakeBridge.Observer.PythonImage.route_key!(right["path"])
  end

  defp not_acquired!(command) do
    true = command["state"] == "not_acquired" and is_nil(command["os_pid"])
    true = command["root_exit_observed"] == false and is_nil(command["exit_code"])
    true = Enum.all?(~w(stdout stderr scope target), &is_nil(command[&1]))
    :ok
  end

  defp original!(command) do
    exact!(command, ~w(state os_pid spawn_completed root_exit_observed exit_code stdout stderr))
    true = command["spawn_completed"] == true
    if is_nil(command["os_pid"]) do
      true = command["state"] in ~w(spawn_failed expired_before_spawn)
      true = command["root_exit_observed"] == false and is_nil(command["exit_code"])
      true = is_nil(command["stdout"]) and is_nil(command["stderr"])
    else
      true = is_integer(command["os_pid"]) and command["os_pid"] > 0 and command["root_exit_observed"] == true
      true = command["state"] in ~w(exited deadline_or_wait_failed output_limit)
      true = is_nil(command["exit_code"]) or is_integer(command["exit_code"])
      for name <- ~w(stdout stderr) do
        channel = command[name]
        exact!(channel, ~w(eof reader_joined limit retained_bytes observed_bytes output_limit sha256))
        true = channel["eof"] == true and channel["reader_joined"] == true and channel["limit"] == 8_388_608
        true = is_integer(channel["retained_bytes"]) and channel["retained_bytes"] in 0..8_388_608
        true = is_integer(channel["observed_bytes"]) and channel["observed_bytes"] >= channel["retained_bytes"]
        true = channel["output_limit"] == (channel["observed_bytes"] > 8_388_608)
        digest!(channel["sha256"])
      end
    end
  end

  defp digest!(value), do: true = is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp exact!(value, keys), do: true = is_map(value) and Enum.sort(Map.keys(value)) == Enum.sort(keys)
end
