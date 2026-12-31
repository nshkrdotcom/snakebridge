defmodule SnakeBridge.FoundationContractTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Foundation.{Host, Registry, Report, Runner}
  alias SnakeBridge.Qualification.Manifest

  @tag :tmp_dir
  test "finite requirements retain every target, language and interaction independently", %{tmp_dir: root} do
    required = Registry.required!()
    assert length(required["coordinates"]) == 454
    for case_id <- ~w(Q-05 Q-32) do
      rows = Enum.filter(required["coordinates"], &(&1["case_id"] == case_id and &1["owner"] == "vertical" and &1["variant"] == "full" and &1["carrier"] != "local"))
      assert length(rows) == 96
      assert length(Enum.uniq_by(rows, &Map.take(&1, ~w(language target route custody interaction)))) == 96
    end
    partitions = for target <- Registry.targets() do
      host = %{"target" => target, "os" => if(String.ends_with?(target, "msvc"), do: "windows", else: "linux")}
      Registry.select!("all", host, required)
    end
    combined = Enum.concat(partitions)
    assert length(combined) == 474
    assert length(Enum.uniq_by(combined, & &1["id"])) == 474
    assert Enum.sort(Enum.map(combined, & &1["id"])) == Enum.sort(Enum.map(Registry.all_coordinates(required), & &1["id"]))
    assert Enum.count(combined, &(&1["owner"] == "experiment")) == 20
    path = Manifest.write!(Path.join(root, "reduced.json"), Map.update!(required, "coordinates", &tl/1))
    assert_raise MatchError, fn -> Registry.required!(path) end
  end

  @tag :tmp_dir
  test "a copied report cannot relabel its host, seed, source, tool or capability", %{tmp_dir: root} do
    {record, spec} = fixture(root)
    assert Report.valid!(record, spec, root) == record
    variants = [
      put_in(record, ["host", "host_id"], "another-native-host"),
      Map.update!(record, "seed", &(&1 + 1)),
      put_in(record, ["source_identity", "sub"], String.duplicate("0", 64)),
      update_in(record, ["results"], fn [row] -> [%{row | "witnesses" => []}] end),
      update_in(record, ["results"], fn [row] -> [put_in(row, ["procedure", "supported"], false)] end),
      update_in(record, ["results"], fn [row] -> [%{row | "commands" => []}] end),
      update_in(record, ["results"], fn [row] -> [put_in(row, ["cleanup", "state"], "unresolved")] end),
      Map.put(record, "results", record["results"] ++ record["results"])
    ]
    for candidate <- variants do
      assert_raise MatchError, fn -> Report.valid!(Report.seal(candidate), spec, root) end
    end
    File.write!(Path.join(root, "command.log"), "changed after report sealing")
    assert_raise MatchError, fn -> Report.valid!(record, spec, root) end
  end

  @tag :tmp_dir
  test "evidence cannot escape its selected directory or certify retained debt without its original obligations", %{tmp_dir: root} do
    {record, spec} = fixture(root)
    escaped = update_in(record, ["results"], fn [row] ->
      [%{row | "evidence" => [%{"path" => "../escaped.json", "sha256" => String.duplicate("0", 64), "bytes" => 0}]}]
    end)
    assert_raise MatchError, fn -> Report.valid!(Report.seal(escaped), spec, root) end
    retained = update_in(record, ["results"], fn [row] -> [put_in(row, ["cleanup", "state"], "retained")] end)
    assert_raise MatchError, fn -> Report.valid!(Report.seal(retained), spec, root) end
  end

  test "a returned fixture cannot turn retained original cleanup into a clean parent cell" do
    host = %{"target" => hd(Registry.targets()), "os" => "linux", "seed" => 19}
    [row] = Registry.select!("Q-01", host)
    identity = Map.new(~w(sub snakepit snakebridge), &{&1, Manifest.hash(&1)})
    context = %{host: host, source_identity: identity}
    report = %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => row["case_id"],
      "target" => host["target"], "state" => "executed_passed", "seed" => host["seed"],
      "source_identity" => identity, "witnesses" => row["witnesses"],
      "observations" => %{"scope" => "isolated receipt-validation unit input"},
      "barriers" => ["actual_owned_retirement"], "cleanup" => "complete"}
    assert Runner.validate_fixture!(report, row, context) == report
    assert Runner.validate_fixture!(%{report | "cleanup" => "not_owned"}, row, context)
    for retained <- ~w(retained unresolved closing) do
      assert_raise MatchError, fn ->
        Runner.validate_fixture!(%{report | "cleanup" => retained}, row, context)
      end
    end
  end

  @tag :tmp_dir
  test "an extracted SDK inventory never inherits checkout cache exclusions", %{tmp_dir: root} do
    path = Path.join(root, "Cargo.toml")
    bytes = "# synthetic inventory unit fixture\n"
    File.write!(path, bytes, [:exclusive])
    File.chmod!(path, 0o644)
    inventory = [%{"path" => "Cargo.toml", "bytes" => byte_size(bytes),
      "sha256" => Manifest.hash(bytes), "mode" => "0o644"}]
    assert :ok == SnakeBridge.Qualification.PackageInputs.verify_inventory!(root, inventory)
    File.mkdir!(Path.join(root, "target"))
    File.write!(Path.join(root, "target/unrecorded.rs"), "unrecorded artifact input", [:exclusive])
    assert_raise MatchError, fn -> SnakeBridge.Qualification.PackageInputs.verify_inventory!(root, inventory) end
  end

  @tag :tmp_dir
  test "the frozen environment includes importable bytecode and hidden nested files", %{tmp_dir: root} do
    File.mkdir!(Path.join(root, "__pycache__"))
    cache = Path.join(root, "__pycache__/owned.cpython-313.pyc")
    File.write!(cache, "synthetic inventory fixture bytes", [:exclusive])
    assert [] == Manifest.tree!(root)
    inventory = Manifest.complete_tree!(root)
    assert [%{"path" => "__pycache__/owned.cpython-313.pyc"}] = inventory
    assert true == Manifest.verify_complete_tree!(root, inventory)
    File.write!(cache, "changed importable bytes")
    assert_raise MatchError, fn -> Manifest.verify_complete_tree!(root, inventory) end
  end

  # Synthetic validator inputs are deliberately isolated test data. These are
  # never passed to the native runner, published or represented as qualification.
  defp fixture(root) do
    spec = Registry.required!()
    tool_hash = Manifest.hash("synthetic verifier test executable")
    tool = %{"path" => Path.join(root, "unit-tool"), "sha256" => tool_hash, "version" => "unit-1"}
    repos = Map.new(~w(sub snakepit snakebridge), fn name ->
      inventory = [%{"path" => "unit-fixture", "bytes" => 0, "sha256" => Manifest.hash("")}]
      path = Manifest.write!(Path.join([root, "source-inventories", name <> ".json"]), inventory)
      {name, %{"root" => Path.join(root, name), "head" => String.duplicate("1", 40),
        "source_manifest" => Manifest.commitment!(path), "source_sha256" => Manifest.hash(Manifest.canonical(inventory))}}
    end)
    host = %{"host_id" => "unit-validator", "controller_host_id" => "unit-controller", "target" => hd(Registry.targets()),
      "os" => "linux", "architecture" => "x86_64", "native" => true, "emulated" => false, "wsl" => false,
      "seed" => 17, "tools" => %{"python" => tool}, "repositories" => repos}
    host_path = Manifest.write!(Path.join(root, "host.json"), host)
    tool_path = Manifest.write!(Path.join(root, "tool-python.json"), %{"status" => "passed", "cleanup" => "root_exit_observed",
      "reason" => "exit", "exit_code" => 0, "executable_sha256" => tool_hash, "argv" => ["--version"], "declared" => "unit-1", "identity" => "unit-1"})
    log = Path.join(root, "command.log")
    File.write!(log, "synthetic validator unit input", [:exclusive])
    artifact = Report.artifact(log, root)
    [coordinate] = Registry.select!("Q-01", host, spec)
    command = %{"executable_sha256" => tool_hash, "argv" => ["unit-fixture"], "cwd" => root, "elapsed_ms" => 1,
      "original_os_pid" => 1, "status" => "passed", "reason" => "exit", "exit_code" => 0, "cleanup" => "root_exit_observed", "output" => artifact}
    row = %{"coordinate" => coordinate, "status" => "executed_passed", "reason" => "", "witnesses" => coordinate["witnesses"],
      "commands" => [command], "evidence" => [artifact], "procedure" => %{"executed" => true, "supported" => true, "prerequisites" => "observed"},
      "observations" => %{"scope" => "synthetic validator unit data"}, "cleanup" => %{"state" => "not_owned", "original_obligations" => []},
      "timing" => %{"started_monotonic_ms" => 1, "finished_monotonic_ms" => 2}}
    record = %{"schema" => "snakebridge.foundation.results/1", "selection" => "Q-01", "required_sha256" => Registry.digest(),
      "host_manifest_sha256" => Manifest.hash(Manifest.bytes!(host_path)), "source_identity" => Map.new(repos, fn {k,r} -> {k,r["source_sha256"]} end),
      "source_revisions" => Map.new(repos, fn {k,r} -> {k,r["head"]} end), "host" => Host.identity(host), "seed" => host["seed"],
      "tool_observations" => %{"python" => Report.artifact(tool_path, root)}, "results" => [row], "state" => "executed_passed", "scope" => spec["result_scope"]}
    # Deliberately synthetic validator input; this is never executed or offered
    # as native-machine evidence. Actual runs obtain the independent OS query.
    native = %{"schema" => "snakebridge.native-host/1", "os" => "linux", "target" => host["target"],
      "architecture" => "x86_64", "beam_architecture" => "x86_64-pc-linux-gnu", "wordsize" => 8,
      "native" => true, "emulated" => false,
      "observation" => %{"elf_machine" => 62, "kernel_machine" => "x86_64",
        "kernel_release" => "synthetic-validator-only", "header_sha256" => tool_hash},
      "probe" => %{"status" => "passed", "cleanup" => "root_exit_observed", "exit_code" => 0,
        "executable_sha256" => tool_hash, "argv" => ["-m"], "elapsed_ms" => 0,
        "original_os_pid" => 1, "reason" => "exit"}}
    record = Map.put(record, "native_identity", native)
    {Report.seal(record), spec}
  end
end
