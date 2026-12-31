defmodule SnakeBridge.Foundation.Report do
  @moduledoc "Closed report validation and actual evidence integrity; hashes are not attestation."
  alias SnakeBridge.Qualification.Manifest
  alias SnakeBridge.Foundation.{Host, Registry, Source}
  @states ~w(executed_passed executed_failed awaiting_host invalid_evidence)
  def seal(record), do: Map.put(record, "receipt_sha256", Manifest.hash(Manifest.canonical(Map.delete(record, "receipt_sha256"))))
  def source_id(sources), do: Manifest.hash(Manifest.canonical(sources))
  def valid!(record, spec, directory) do
    Manifest.exact!(record, spec["record_fields"])
    true = record["schema"] == "snakebridge.foundation.results/1"
    true = record["receipt_sha256"] == seal(record)["receipt_sha256"]
    true = record["required_sha256"] == Registry.digest()
    true = Manifest.digest?(record["host_manifest_sha256"])
    true = Manifest.hash(Manifest.bytes!(Path.join(directory, "host.json"))) == record["host_manifest_sha256"]
    host_input = Manifest.json!(Path.join(directory, "host.json"))
    true = record["host"] == Host.identity(host_input) and record["seed"] == host_input["seed"]
    true = record["scope"] == spec["result_scope"]
    configured_tools = Map.reject(host_input["tools"], fn {_, value} -> is_nil(value) end)
    true = Enum.sort(Map.keys(record["tool_observations"])) == Enum.sort(Map.keys(configured_tools))
    true = is_map(record["tool_observations"]) and map_size(record["tool_observations"]) > 0
    for {name, artifact} <- record["tool_observations"] do
      evidence!(artifact, directory)
      actual = Manifest.json!(Path.join(directory, artifact["path"]))
      true = actual["status"] == "passed" and actual["cleanup"] == "root_exit_observed"
      true = actual["output_complete"] == true and actual["root_exit_observed"] == true and actual["owner_down_observed"] == true
      true = actual["exit_code"] == 0 and actual["reason"] == "exit" and Manifest.digest?(actual["executable_sha256"])
      true = actual["executable_sha256"] == configured_tools[name]["sha256"]
      true = actual["declared"] == configured_tools[name]["version"]
      true = actual["argv"] == if(name == "openssl", do: ["version"], else: ["--version"])
      true = is_binary(actual["identity"]) and String.contains?(actual["identity"], actual["declared"])
    end
    Manifest.exact!(record["source_identity"], ~w(sub snakepit snakebridge))
    true = Enum.all?(record["source_identity"], fn {_, value} -> Manifest.digest?(value) end)
    Manifest.exact!(record["source_revisions"], ~w(sub snakepit snakebridge))
    true = Enum.all?(record["source_revisions"], fn {_, value} -> is_binary(value) and Regex.match?(~r/\A[0-9a-f]{40}\z/, value) end)
    Manifest.exact!(record["source_observations"], ~w(sub snakepit snakebridge))
    for name <- ~w(sub snakepit snakebridge) do
      expected = Map.fetch!(host_input["repositories"], name)
      inventory_bytes = Manifest.bytes!(Path.join([directory, "source-inventories", name <> ".json"]))
      true = Manifest.hash(inventory_bytes) == expected["source_manifest"]["sha256"]
      document = Manifest.decode!(inventory_bytes)
      inventory = Source.manifest!(document, name)
      true = Source.hash(inventory) == expected["source_sha256"]
      observation = Map.fetch!(record["source_observations"], name)
      Manifest.exact!(observation, ~w(source_sha256 files bytes_and_types mode_evidence))
      true = observation["source_sha256"] == expected["source_sha256"] and observation["files"] == length(inventory)
      true = observation["bytes_and_types"] == "observed_complete"
      true = observation["mode_evidence"] == if(host_input["os"] == "windows",
        do: "pinned_delivery_manifest_intent; Windows executable bits not inferred; Q29 staged Git modes remain separate",
        else: "observed_posix_executable_bit")
      true = record["source_identity"][name] == expected["source_sha256"]
      true = record["source_revisions"][name] == expected["head"]
    end
    true = record["state"] in @states and is_integer(record["seed"]) and record["seed"] in 0..4_294_967_295
    host = record["host"]
    Manifest.exact!(host, ~w(host_id controller_host_id target os architecture native emulated wsl))
    true = host["target"] in Registry.targets() and host["native"] == true and host["emulated"] == false and host["wsl"] == false
    true = is_list(record["results"]) and record["results"] != []
    expected = Registry.select!(record["selection"], host, spec)
    true = Enum.sort(Enum.map(record["results"], & &1["coordinate"]["id"])) == Enum.sort(Enum.map(expected, & &1["id"]))
    expected = Map.new(expected, &{&1["id"], &1})
    Enum.each(record["results"], &row!(&1, expected, spec, directory, host, configured_tools))
    true = record["state"] == state(record["results"])
    record
  end
  defp row!(row, expected, spec, directory, host, tools) do
    Manifest.exact!(row, spec["result_fields"])
    coordinate = row["coordinate"]
    true = coordinate == Map.fetch!(expected, coordinate["id"])
    true = row["status"] in @states and is_binary(row["reason"]) and byte_size(row["reason"]) <= 1024
    true = is_list(row["witnesses"]) and Enum.uniq(row["witnesses"]) == row["witnesses"]
    true = is_list(row["commands"]) and length(row["commands"]) <= 512
    true = is_list(row["evidence"]) and length(row["evidence"]) <= 512
    Enum.each(row["evidence"], &evidence!(&1, directory))
    Manifest.exact!(row["cleanup"], ~w(state original_obligations))
    true = row["cleanup"]["state"] in ~w(not_started complete not_owned retained unresolved)
    true = is_list(row["cleanup"]["original_obligations"]) and length(row["cleanup"]["original_obligations"]) <= 128
    if row["cleanup"]["state"] == "retained", do: true = row["cleanup"]["original_obligations"] != []
    Manifest.exact!(row["timing"], ~w(started_monotonic_ms finished_monotonic_ms))
    true = is_integer(row["timing"]["started_monotonic_ms"]) and is_integer(row["timing"]["finished_monotonic_ms"])
    true = row["timing"]["finished_monotonic_ms"] >= row["timing"]["started_monotonic_ms"]
    true = is_map(row["observations"]) and is_map(row["procedure"])
    if row["status"] == "executed_passed" do
      true = Registry.applicable?(coordinate, host)
      true = Enum.sort(row["witnesses"]) == Enum.sort(coordinate["witnesses"])
      true = row["commands"] != [] and row["evidence"] != []
      true = row["cleanup"]["state"] in ~w(complete not_owned retained)
      true = row["procedure"]["executed"] == true and row["procedure"]["supported"] == true
      true = row["procedure"]["prerequisites"] == "observed"
      for command <- row["commands"] do
        Manifest.exact!(command, ~w(executable_sha256 argv cwd elapsed_ms original_os_pid status reason exit_code cleanup output original_deadline_ms command_id ownership_directory output_complete root_exit_observed owner_down_observed))
        true = command["executable_sha256"] in Enum.map(tools, fn {_, tool} -> tool["sha256"] end)
        true = Manifest.digest?(command["executable_sha256"]) and Path.type(command["cwd"]) == :absolute
        true = is_list(command["argv"]) and length(command["argv"]) <= 128
        true = command["status"] == "passed" and command["reason"] == "exit" and command["exit_code"] == 0
        true = command["output_complete"] == true and command["root_exit_observed"] == true and command["owner_down_observed"] == true
        true = Manifest.id?(command["command_id"]) and is_integer(command["original_deadline_ms"])
        true = Path.type(command["ownership_directory"]) == :absolute
        true = command["cleanup"] == "root_exit_observed" and is_integer(command["original_os_pid"]) and command["original_os_pid"] > 0
        true = is_integer(command["elapsed_ms"]) and command["elapsed_ms"] >= 0
        evidence!(command["output"], directory)
      end
    else
      true = row["reason"] != ""
    end
    row
  end
  def evidence!(artifact, directory) do
    Manifest.exact!(artifact, ~w(path bytes sha256))
    path = artifact["path"]
    true = is_binary(path) and Path.type(path) == :relative and not String.contains?(path, ["\\", <<0>>])
    true = Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."]))
    true = is_integer(artifact["bytes"]) and artifact["bytes"] in 0..67_108_864 and Manifest.digest?(artifact["sha256"])
    bytes = Manifest.bytes!(Path.join(directory, path))
    true = byte_size(bytes) == artifact["bytes"] and Manifest.hash(bytes) == artifact["sha256"]
    artifact
  end
  def artifact(path, directory) do
    relative = Path.relative_to(Path.expand(path), Path.expand(directory))
    bytes = Manifest.bytes!(path)
    %{"path" => relative, "bytes" => byte_size(bytes), "sha256" => Manifest.hash(bytes)}
  end
  def state(rows) do
    cond do
      Enum.any?(rows, &(&1["status"] == "invalid_evidence")) -> "invalid_evidence"
      Enum.any?(rows, &(&1["status"] == "executed_failed")) -> "executed_failed"
      Enum.any?(rows, &(&1["status"] == "awaiting_host")) -> "awaiting_host"
      rows != [] and Enum.all?(rows, &(&1["status"] == "executed_passed")) -> "executed_passed"
      true -> "invalid_evidence"
    end
  end
  def verify(directory, required) do
    spec = Registry.required!(required)
    paths = Path.wildcard(Path.join(directory, "*/results.json")) |> Enum.sort()
    true = paths != [] and length(paths) <= 2048
    records = Enum.map(paths, fn path -> valid!(Manifest.json!(path), spec, Path.dirname(path)) end)
    true = length(Enum.uniq(Enum.map(records, & &1["source_identity"]))) == 1
    true = length(Enum.uniq(Enum.map(records, & &1["source_revisions"]))) == 1
    # Failed rounds remain durable evidence but must be outside the deliberately
    # selected aggregate directory. Duplicate successes cannot hide failures.
    rows = Enum.flat_map(records, & &1["results"])
    true = length(rows) == length(Enum.uniq_by(rows, & &1["coordinate"]["id"]))
    expected = Map.new(spec["coordinates"] ++ Registry.experiment_coordinates(spec), &{&1["id"], &1})
    actual = Map.new(rows, &{&1["coordinate"]["id"], &1})
    true = Enum.all?(Map.keys(actual), &Map.has_key?(expected, &1))
    missing = Map.keys(expected) -- Map.keys(actual)
    state = if missing == [], do: state(rows), else: "awaiting_host"
    %{"schema" => "snakebridge.foundation.aggregate/1", "required_sha256" => Registry.digest(),
      "source_identity" => hd(records)["source_identity"], "state" => state,
      "expected" => map_size(expected), "observed" => map_size(actual), "missing" => Enum.sort(missing),
      "qualified" => state == "executed_passed", "scope" => spec["result_scope"]}
  end
end
