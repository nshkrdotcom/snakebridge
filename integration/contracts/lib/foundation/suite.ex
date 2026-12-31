defmodule SnakeBridge.Foundation.Suite do
  @moduledoc "Source-owned semantic suites with retained assertions and independently executed native histories."
  alias SnakeBridge.Foundation.{Host, Registry}
  alias SnakeBridge.Qualification.{Command, Manifest}
  @project Path.expand("../..", __DIR__)
  @root Path.expand("../..", @project)
  @compiler ~w(compiler_test.exs review_contract_test.exs unified_ir_test.exs structural_ffi_test.exs slice1_ffi_regressions_test.exs slice4_discovery_quality_test.exs)
  @observer ~w(build_test.exs publication_test.exs sealing_test.exs command_test.exs command_lane_test.exs command_retirement_test.exs authoring_environment_test.exs operation_admission_test.exs)

  def run(case_id, host, output) do
    true = Path.type(output) == :absolute and not File.exists?(output)
    [coordinate] = Enum.filter(Registry.select!(case_id, host), &(&1["owner"] in ~w(authoring semantics reflection consumers diagnostics)))
    Command.audit_root!(Path.join(Path.dirname(output), "commands"))
    directory = Path.join(Path.dirname(output), "suite")
    File.mkdir!(directory)
    {observations, barriers} = execute(case_id, host, directory)
    Host.verify_sources!(host)
    record = %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => case_id,
      "target" => host["target"], "state" => "executed_passed", "witnesses" => coordinate["witnesses"],
      "source_identity" => Map.new(host["repositories"], fn {name, repo} -> {name, repo["source_sha256"]} end),
      "seed" => host["seed"], "observations" => observations, "cleanup" => "complete", "barriers" => barriers}
    Manifest.write!(output, record)
  end

  defp execute("Q-21", host, directory) do
    tools = Host.input!(host, "authoring")
    true = tools["host_id"] == host["host_id"] and tools["target"] == host["target"]
    SnakeBridge.Observer.Command.configure_receipt!(host["inputs"]["authoring"]["path"], Path.join(directory, "authoring-audit"))
    compiler = exunit!(host, Path.join(@root, "core/snakebridge_compiler"), @compiler, Path.join(directory, "compiler"))
    observer = exunit!(host, Path.join(@root, "tools/snakebridge_observer"), @observer, Path.join(directory, "observer"))
    output = Path.join(directory, "python-authoring.json")
    source = Path.join(@project, "fixtures/foundation/python_tools.py")
    author = tools["tools"]["observer_python"]
    {program, environment} = SnakeBridge.Observer.PythonImage.launch!(author["executable"], author["image"], [])
    command = command_path!(program, ["-I", "-B", source, "--bridge", @root, "--output", output, "--selection", "full"],
      @project, directory, "python-authoring", environment, host["watchdogs"]["tool_ms"])
    python = Manifest.json!(output)
    true = python["schema"] == "snakebridge.foundation.python-tools/1" and python["state"] == "executed_passed"
    true = python["failures"] == 0 and python["skipped"] == 0 and python["source_unchanged"] == true
    true = python["selection"] == "full" and python["python_executable_sha256"] == author["sha256"]
    expected = ~w(tools/snakebridge_observer/test/python/test_observer.py tools/snakebridge_observer/test/python/test_reviewed_observer.py tools/snakebridge_observer/test/python/test_etf.py tools/snakebridge_observer/test/python/test_native_owner.py tools/snakebridge_observer/test/python/test_native_scope_cli.py integration/contracts/test/development_prepare_test.py integration/contracts/test/capture_command_test.py tools/snakebridge_observer/test/python/test_static_analysis.py tools/snakebridge_observer/test/python/test_installation.py)
    true = Enum.sort(Enum.map(python["files"], & &1["path"])) == Enum.sort(expected)
    true = python["test_count"] == Enum.sum(Enum.map(python["files"], & &1["tests"]))
    true = length(python["tests"]) == python["test_count"] and Enum.all?(python["tests"], &(&1["state"] == "passed"))
    true = length(Enum.uniq_by(python["tests"], & &1["id"])) == python["test_count"]
    for file <- python["source_inventory"] do
      bytes = Manifest.bytes!(Path.join(@root, file["path"]))
      true = byte_size(bytes) == file["bytes"] and Manifest.hash(bytes) == file["sha256"]
    end
    native = Enum.filter(python["tests"], &String.contains?(&1["id"], ".NativeOwnerTests."))
    true = length(native) == 7 and Enum.all?(native, &is_map(&1["observations"]))
    scopes = Enum.filter(python["tests"], &String.contains?(&1["id"], ".NativeScopeCliTests."))
    true = length(scopes) == 2 and Enum.all?(scopes, &is_map(&1["observations"]))
    {%{"compiler" => compiler, "observer" => observer, "python_authoring" => python,
      "python_command" => command, "scope" => "actual fixed source suites; package and native release qualification are separate"},
      ["reviewed plan refusal and canonical emission assertions completed", "publication races and seal drift assertions completed",
       "actual native process wait and independently held original EOF reader retained admission",
       "failed termination request retained the original live child until external release",
       "acquired receipt failure prevented target activation and original disposal was observed",
       "actual copied virtual environment preserved the selected interpreter and environment"]}
  end

  defp execute("Q-22", host, directory) do
    reports = exunit!(host, @project, ~w(semantic_properties_test.exs reflection_properties_test.exs), Path.join(directory, "histories"))
    histories = histories!(Path.join(directory, "histories/history"), host, %{"python" => 100, "rust" => 100, "reflection" => 102})
    {%{"exunit" => reports, "native_foreign_model_histories" => histories},
      ["native oracle exit observed before each foreign comparison", "original foreign custody cleanup confirmed for every history", "seeded generated histories and fixed discriminators completed"]}
  end

  defp execute("Q-23", host, directory) do
    reports = exunit!(host, @project, ~w(reflection_properties_test.exs), Path.join(directory, "reflection"))
    histories = histories!(Path.join(directory, "reflection/history"), host, %{"reflection" => 102})
    path = Path.join(directory, "python.json")
    source = Path.join(@project, "fixtures/foundation/python_suites.py")
    command = command!(host, "python", ["-I", "-B", source, "--bridge", @root,
      "--pit", host["repositories"]["snakepit"]["root"], "--output", path], @project, directory, "python",
      [{"SNAKEPIT_TEST_OPENSSL", Host.tool!(host, "openssl")}])
    python = Manifest.json!(path)
    true = python["schema"] == "snakebridge.foundation.python/1" and python["state"] == "executed_passed"
    true = python["failures"] == 0 and python["skipped"] == 0 and python["test_count"] > 0
    true = python["source_unchanged"] == true and Manifest.digest?(python["source_sha256"])
    true = python["python_executable_sha256"] == host["tools"]["python"]["sha256"]
    true = length(python["tests"]) == python["test_count"] and Enum.all?(python["tests"], &(&1["state"] == "passed"))
    true = length(Enum.uniq_by(python["tests"], & &1["id"])) == python["test_count"]
    expected = ~w(core/snakebridge_runtime/test/python/test_guest.py core/snakebridge_runtime/test/python/test_linked_contract.py python/tests/test_linked.py python/tests/test_foundation.py python/tests/test_application.py python/tests/test_application_session.py)
    true = Enum.sort(Enum.map(python["files"], & &1["path"])) == Enum.sort(expected)
    for file <- python["files"] do
      true = file["tests"] > 0 and file["sha256"] == Manifest.hash(Manifest.bytes!(Path.join(@root, file["path"])))
    end
    support = ~w(integration/contracts/fixtures/python/reflection_fixture.py integration/contracts/fixtures/foundation/native_reflection.py integration/contracts/fixtures/foundation/effect_ledger.py)
    true = Enum.sort(Enum.map(python["fixture_inventory"], & &1["path"])) == Enum.sort(expected ++ support)
    for file <- python["fixture_inventory"] do
      true = file["sha256"] == Manifest.hash(Manifest.bytes!(Path.join(@root, file["path"])))
    end
    {%{"exunit" => reports, "native_foreign_model_histories" => histories, "python" => python,
      "python_command" => command, "scope" => "source semantic suites; no installed-package qualification inferred"},
      ["rich values and ordered omission compared with independent native calls", "terminal cursor close observed once",
       "external fixture journal fsync preceded actual process loss without a terminal result",
       "explicit new idempotent and non-idempotent attempts retained application effect semantics",
       "known copied result and independently live sibling remained valid while original foreign finalizer was held",
       "controller connection close did not reclaim independently owned native process",
       "staging, conversion, finalizer, one-use and application factory assertions executed"]}
  end

  defp execute("Q-28", host, directory) do
    tests = exunit!(host, @project, ~w(diagnostics_histories_test.exs), Path.join(directory, "diagnostics"))
    expected = ~w(Q28.redaction Q28.nonauthority Q28.bounded_subscribers)
    true = Enum.sort(Enum.map(tests["assertions"]["tests"], & &1["witness"])) == Enum.sort(expected)
    histories = for name <- ~w(redaction nonauthority bounded-subscribers) do
      path = Path.join([directory, "diagnostics/history", "diagnostics-" <> name <> ".json"])
      history = Manifest.json!(path)
      Manifest.exact!(history, ~w(schema state history seed observations source_identity))
      true = history["schema"] == "snakebridge.diagnostics.history/1" and history["state"] == "executed_passed"
      true = history["history"] == name and history["seed"] == host["seed"]
      true = history["source_identity"] == Map.new(host["repositories"], fn {repo, spec} -> {repo, spec["source_sha256"]} end)
      %{"receipt" => Manifest.commitment!(path), "observations" => history["observations"]}
    end
    {%{"exunit" => tests, "histories" => histories},
      ["actual native and binding exceptions observed without default-log sentinel disclosure",
       "original invocation and independent sibling observed while diagnostic callback remained held",
       "diagnostic owner DOWN did not release its live callback or the original invocation",
       "64 original subscriber owners and 64 held inlet wakes refused the next admission",
       "actual subscriber monitor removal preceded replacement subscription"]}
  end

  defp execute("Q-32", host, directory) do
    tests = exunit!(host, @project, ~w(consumer_histories_test.exs generation_test.exs direct_test.exs command_lane_test.exs),
      Path.join(directory, "consumers"))
    consumer_paths = for name <- ~w(mixed-catalogs selected-pools) do
      path = Path.join([directory, "consumers", "history", name <> ".json"])
      record = Manifest.json!(path)
      true = record["schema"] == "snakebridge.consumers.assertions/1" and record["state"] == "executed_passed"
      true = record["seed"] == host["seed"]
      true = record["source_identity"] == Map.new(host["repositories"], fn {name, repo} -> {name, repo["source_sha256"]} end)
      Manifest.commitment!(path)
    end
    examples_path = Path.join(directory, "examples.json")
    cases = for language <- ~w(python rust), sample <- ~w(basic concurrent media), do: [language, sample]
    examples = command!(host, "mix", ["run", "render.exs", "stdio" | List.flatten(cases)],
      Path.join(@root, "examples"), directory, "examples",
      [{"MIX_ENV", "prod"}, {"SNAKEBRIDGE_FOUNDATION_EXAMPLE_OUTPUT", examples_path}])
    report = Manifest.json!(examples_path)
    Manifest.exact!(report, ~w(schema state route examples))
    true = report["schema"] == "snakebridge.examples.assertions/1" and report["state"] == "executed_passed"
    true = report["route"] == "stdio" and length(report["examples"]) == 6
    true = Enum.map(report["examples"], &[&1["language"], &1["sample"]]) == cases
    for row <- report["examples"] do
      Manifest.exact!(row, ~w(language sample status cleanup))
      true = row["status"] == "executed_passed"
      true = length(row["cleanup"]) == if(row["sample"] == "concurrent", do: 3, else: 1)
      true = length(Enum.uniq_by(row["cleanup"], & &1["id"])) == length(row["cleanup"])
      for original <- row["cleanup"] do
        true = original["state"] == "confirmed" and original["containment"] in ~w(root group strong)
        true = original["termination_reason"] == "natural" and original["root_exit"] in ["{:code, 0}", "{:windows_code, 0}"]
      end
    end
    {%{"consumer_exunit" => tests, "consumer_receipts" => consumer_paths, "examples" => report,
      "examples_command" => examples, "examples_receipt" => Manifest.commitment!(examples_path)},
      ["both native language guests ready before cross-catalog and cross-owner refusals",
       "valid calls reused each original session after refusals",
       "separately selected pool used two actual guest processes and returned to zero outstanding jobs",
       "all six preserved example programs completed and every original guest cleanup confirmed"]}
  end

  defp exunit!(host, cwd, files, directory) do
    File.mkdir!(directory)
    histories = Path.join(directory, "history")
    File.mkdir!(histories)
    report_path = Path.join(directory, "assertions.json")
    formatter = Path.join(@project, "fixtures/foundation/formatter.exs")
    true = File.regular?(formatter)
    selected = Enum.map(files, &Path.join("test", &1))
    for file <- selected, do: true = File.regular?(Path.join(cwd, file))
    source_inputs = Manifest.write!(Path.join(directory, "source-inputs.json"), host["repositories"])
    env = [{"MIX_ENV", "test"}, {"SNAKEBRIDGE_FOUNDATION_SOURCES", source_inputs}, {"SNAKEBRIDGE_FOUNDATION_ASSERTIONS", report_path},
      {"SNAKEBRIDGE_FOUNDATION_OUTPUT", histories}, {"PYTHONDONTWRITEBYTECODE", "1"},
      {"SNAKEBRIDGE_TOOL_CARGO", Host.tool!(host, "cargo")},
      {"SNAKEBRIDGE_TOOL_PYTHON", Host.tool!(host, "python")}]
    command = command!(host, "mix", ["test" | selected] ++ ["--include", "slow", "--include", "local",
      "--seed", Integer.to_string(host["seed"]), "--warnings-as-errors"], cwd, directory, "exunit", env)
    report = Manifest.json!(report_path)
    Manifest.exact!(report, ~w(schema seed tests started_monotonic_ms finished_monotonic_ms))
    true = report["schema"] == "snakebridge.foundation.exunit/1" and report["seed"] == host["seed"]
    true = report["tests"] != [] and Enum.all?(report["tests"], &(&1["status"] == "passed"))
    true = length(Enum.uniq_by(report["tests"], &{&1["module"], &1["name"]})) == length(report["tests"])
    actual = Enum.map(report["tests"], & &1["file"]) |> Enum.uniq() |> Enum.sort()
    true = actual == Enum.sort(Enum.map(selected, &Path.join(cwd, &1)))
    inventory = Enum.map(selected, fn file -> %{"path" => Path.join(cwd, file),
      "sha256" => Manifest.hash(Manifest.bytes!(Path.join(cwd, file)))} end)
    %{"command" => command, "assertions" => report, "sources" => inventory,
      "formatter_sha256" => Manifest.hash(Manifest.bytes!(formatter))}
  end

  defp histories!(directory, host, budgets) do
    false = Path.wildcard(Path.join(directory, "*/failure.json")) != []
    paths = Path.wildcard(Path.join(directory, "*/result.json")) |> Enum.sort()
    observations = Enum.map(paths, fn path ->
      result = Manifest.json!(path)
      true = result["state"] == "executed_passed" and result["seed"] == host["seed"]
      true = result["source_identity"] == Map.new(host["repositories"], fn {name, repo} -> {name, repo["source_sha256"]} end)
      true = result["actual"] == result["expected"] and result["native"] == result["expected"]
      command = result["native_command"]
      true = command["status"] == "passed" and command["cleanup"] == "root_exit_observed" and command["exit_code"] == 0
      language = if result["schema"] == "snakebridge.reflection.history-result/1", do: "reflection", else: result["language"]
      true = Map.has_key?(budgets, language)
      cleanup = if language == "reflection", do: result["native_cleanup"], else: result["custody"]
      true = cleanup["cleanup"] == "confirmed"
      true = Manifest.digest?(result["oracle_sha256"]) and Manifest.digest?(result["input_sha256"])
      %{"language" => language, "path" => path, "sha256" => Manifest.hash(Manifest.bytes!(path))}
    end)
    counts = Enum.frequencies_by(observations, & &1["language"])
    for {language, minimum} <- budgets, do: true = Map.get(counts, language, 0) >= minimum
    %{"counts" => counts, "minimum" => budgets, "receipts" => observations}
  end

  defp command!(host, tool, argv, cwd, directory, name, environment) do
    command_path!(Host.tool!(host, tool), argv, cwd, directory, name, environment, host["watchdogs"]["tool_ms"])
  end
  defp command_path!(executable, argv, cwd, directory, name, environment, timeout) do
    receipt = Command.run(executable, argv, cwd, timeout, 16_777_216, environment)
    path = Path.join(directory, name <> ".log")
    File.write!(path, receipt.output, [:exclusive])
    record = receipt |> Map.delete(:output) |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("cwd", cwd) |> Map.put("output", %{"path" => path, "sha256" => Manifest.hash(receipt.output)})
    Manifest.write!(Path.join(directory, name <> ".command.json"), record)
    true = receipt.status == "passed" and receipt.cleanup == "root_exit_observed" and receipt.exit_code == 0
    record
  end
end
