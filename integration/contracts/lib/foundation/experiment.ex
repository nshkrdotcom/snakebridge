defmodule SnakeBridge.Foundation.Experiment do
  @moduledoc "Finite causal histories. Independent component tests cannot be joined into a fictitious live session."
  alias SnakeBridge.Foundation.{Host, Registry}
  alias SnakeBridge.Qualification.{Command, Manifest}
  @project Path.expand("../..", __DIR__)
  @registry Path.join(@project, "qualification/experiments.schema.json")
  @coordinate ~w(id target route custody interaction variant language carrier)

  def requirements!(experiment, target) do
    true = experiment in ~w(EXP-A EXP-B EXP-C EXP-D EXP-E) and target in Registry.targets()
    spec = Manifest.json!(@registry)
    Manifest.exact!(spec, ~w(schema scope coordinates))
    true = spec["schema"] == "snake.foundation.experiments/1"
    true = length(spec["coordinates"]) == 204
    ids = Enum.map(spec["coordinates"], & &1["coordinate"]["id"])
    true = ids == Enum.sort(ids) and ids == Enum.uniq(ids)
    required = Registry.required!()
    for row <- spec["coordinates"] do
      Manifest.exact!(row, ~w(experiment owner coordinate witnesses))
      Manifest.exact!(row["coordinate"], @coordinate)
      true = row["experiment"] in ~w(EXP-A EXP-B EXP-C EXP-D EXP-E)
      true = row["coordinate"]["target"] in Registry.targets()
      true = row["owner"] == owner(row["experiment"])
      true = row["witnesses"] != [] and Enum.uniq(row["witnesses"]) == row["witnesses"]
      true = row["witnesses"] -- required["experiments"][row["experiment"]]["witnesses"] == []
    end
    rows = Enum.filter(spec["coordinates"], &(&1["experiment"] == experiment and &1["coordinate"]["target"] == target))
    true = length(rows) == Map.fetch!(%{"EXP-A" => 16, "EXP-B" => 16, "EXP-C" => 12, "EXP-D" => 4, "EXP-E" => 3}, experiment)
    rows
  end

  def run(experiment, host, host_path, output) do
    requirements = requirements!(experiment, host["target"])
    selected_owner = owner(experiment)
    {source, cwd, input} = producer(selected_owner, host, host_path)
    true = File.regular?(source)
    directory = Path.join(Path.dirname(output), "causal-history")
    File.mkdir!(directory)
    part_path = Path.join(directory, "part.json")
    args = ["run", "--no-start", source, "--experiment", experiment, "--host", input, "--output", part_path]
    command = Command.run(Host.tool!(host, "mix"), args, cwd, host["watchdogs"]["tool_ms"], 16_777_216,
      [{"MIX_ENV", "test"}, {"PYTHONDONTWRITEBYTECODE", "1"}])
    log = Path.join(directory, "owner.log")
    File.write!(log, command.output, [:exclusive])
    receipt = command |> Map.delete(:output) |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("cwd", cwd) |> Map.put("output", Manifest.commitment!(log))
    Manifest.write!(Path.join(directory, "owner.command.json"), receipt)
    true = command.status == "passed" and command.cleanup == "root_exit_observed" and command.exit_code == 0
    part = validate_part!(Manifest.json!(part_path), experiment, selected_owner, host, requirements)
    Host.verify_sources!(host)
    [coordinate] = Registry.select!(experiment, host)
    record = %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => experiment,
      "target" => host["target"], "state" => "executed_passed", "seed" => host["seed"],
      "source_identity" => source_identity(host), "witnesses" => coordinate["witnesses"],
      "cleanup" => "complete", "barriers" => ["every required causal cell returned with original cleanup evidence"],
      "observations" => %{"scope" => "exact_experiment_only", "joins" => Registry.required!()["experiments"][experiment]["joins"],
        "requirements_sha256" => Manifest.hash(Manifest.bytes!(@registry)), "producer_sha256" => Manifest.hash(Manifest.bytes!(source)),
        "owner_command" => receipt, "part" => part}}
    Manifest.write!(output, record)
  end

  def validate_part!(part, experiment, selected_owner, host, requirements) do
    Manifest.exact!(part, ~w(schema experiment owner target seed source_identity cells commands cleanup))
    true = part["schema"] == "snake.foundation.experiment.part/1" and part["experiment"] == experiment
    true = part["owner"] == selected_owner and part["target"] == host["target"] and part["seed"] == host["seed"]
    true = part["source_identity"] == source_identity(host)
    cleanup!(part["cleanup"])
    expected = Map.new(requirements, &{&1["coordinate"]["id"], &1})
    true = is_list(part["cells"]) and length(part["cells"]) == map_size(expected)
    true = Enum.sort(Enum.map(part["cells"], & &1["coordinate"]["id"])) == Enum.sort(Map.keys(expected))
    for cell <- part["cells"] do
      Manifest.exact!(cell, ~w(coordinate witnesses observations barriers cleanup original_identity))
      required = Map.fetch!(expected, cell["coordinate"]["id"])
      true = cell["coordinate"] == required["coordinate"]
      true = Enum.sort(cell["witnesses"]) == Enum.sort(required["witnesses"])
      true = is_map(cell["observations"]) and Enum.sort(Map.keys(cell["observations"])) == Enum.sort(required["witnesses"])
      true = Enum.all?(cell["observations"], fn {_, facts} -> is_map(facts) and map_size(facts) > 0 end)
      true = is_map(cell["original_identity"]) and map_size(cell["original_identity"]) > 0
      true = is_list(cell["barriers"]) and length(cell["barriers"]) in 2..256
      for {barrier, sequence} <- Enum.with_index(cell["barriers"]) do
        Manifest.exact!(barrier, ~w(id sequence kind original_identity))
        true = Manifest.id?(barrier["id"]) and Manifest.id?(barrier["kind"]) and barrier["sequence"] == sequence
        # Every component of this causal cell must observe the same original
        # native/application identity. A fresh session cannot fill a missing
        # old-socket, expiry or finalizer-debt observation.
        true = barrier["original_identity"] == cell["original_identity"]
      end
      true = length(Enum.uniq_by(cell["barriers"], & &1["id"])) == length(cell["barriers"])
      cleanup!(cell["cleanup"])
    end
    true = is_list(part["commands"]) and length(part["commands"]) in 1..512
    for command <- part["commands"] do
      true = command["status"] == "passed" and command["exit_code"] == 0 and command["cleanup"] == "root_exit_observed"
      true = Manifest.digest?(command["executable_sha256"]) and is_integer(command["original_os_pid"]) and command["original_os_pid"] > 0
      true = is_list(command["argv"]) and Path.type(command["cwd"]) == :absolute
      Manifest.verify!(command["output"])
    end
    part
  end

  defp cleanup!(value) do
    Manifest.exact!(value, ~w(state original_obligations))
    true = value["state"] in ~w(complete not_owned) and value["original_obligations"] == []
  end
  defp source_identity(host), do: Map.new(host["repositories"], fn {name, repository} -> {name, repository["source_sha256"]} end)
  defp owner("EXP-A"), do: "sub"
  defp owner(experiment) when experiment in ~w(EXP-B EXP-C), do: "snakepit"
  defp owner(experiment) when experiment in ~w(EXP-D EXP-E), do: "snakebridge"
  defp producer("sub", host, _) do
    root = host["repositories"]["sub"]["root"]
    pin = host["inputs"]["sub_host"] || throw({:awaiting_host, "actual Sub experiment host required"})
    Manifest.verify!(pin)
    {Path.join(root, "scripts/foundation-experiment.exs"), root, pin["path"]}
  end
  defp producer("snakepit", host, _) do
    root = Path.join(host["repositories"]["snakepit"]["root"], "integration/contracts")
    pin = host["inputs"]["pit_host"] || throw({:awaiting_host, "actual Pit experiment host required"})
    Manifest.verify!(pin)
    {Path.join(root, "fixtures/foundation/experiment.exs"), root, pin["path"]}
  end
  defp producer("snakebridge", _, host_path), do:
    {Path.join(@project, "fixtures/foundation/experiment_history.exs"), @project, host_path}
end
