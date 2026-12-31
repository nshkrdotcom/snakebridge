defmodule SnakeBridge.Foundation.Suite do
  @moduledoc "Source-owned semantic suites with retained assertions and independently executed native histories."
  alias SnakeBridge.Foundation.{Host, Registry}
  alias SnakeBridge.Qualification.{Command, Manifest}
  @project Path.expand("../..", __DIR__)
  @root Path.expand("../..", @project)
  @compiler ~w(compiler_test.exs review_contract_test.exs unified_ir_test.exs structural_ffi_test.exs slice1_ffi_regressions_test.exs slice4_discovery_quality_test.exs)
  @observer ~w(build_test.exs publication_test.exs sealing_test.exs)

  def run(case_id, host, output) do
    true = Path.type(output) == :absolute and not File.exists?(output)
    [coordinate] = Enum.filter(Registry.select!(case_id, host), &(&1["owner"] in ~w(authoring semantics reflection consumers)))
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
    compiler = exunit!(host, Path.join(@root, "core/snakebridge_compiler"), @compiler, Path.join(directory, "compiler"))
    observer = exunit!(host, Path.join(@root, "tools/snakebridge_observer"), @observer, Path.join(directory, "observer"))
    {%{"compiler" => compiler, "observer" => observer, "scope" => "actual fixed source suites; package and native release qualification are separate"},
      ["reviewed plan refusal and canonical emission assertions completed", "publication races and seal drift assertions completed"]}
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
      "--pit", host["repositories"]["snakepit"]["root"], "--output", path], @project, directory, "python", [])
    python = Manifest.json!(path)
    true = python["schema"] == "snakebridge.foundation.python/1" and python["state"] == "executed_passed"
    true = python["failures"] == 0 and python["skipped"] == 0 and python["test_count"] > 0
    true = length(python["tests"]) == python["test_count"] and Enum.all?(python["tests"], &(&1["state"] == "passed"))
    true = length(Enum.uniq_by(python["tests"], & &1["id"])) == python["test_count"]
    expected = ~w(core/snakebridge_runtime/test/python/test_guest.py core/snakebridge_runtime/test/python/test_linked_contract.py python/tests/test_linked.py python/tests/test_foundation.py python/tests/test_application.py)
    true = Enum.sort(Enum.map(python["files"], & &1["path"])) == Enum.sort(expected)
    for file <- python["files"] do
      true = file["tests"] > 0 and file["sha256"] == Manifest.hash(Manifest.bytes!(Path.join(@root, file["path"])))
    end
    {%{"exunit" => reports, "native_foreign_model_histories" => histories, "python" => python,
      "python_command" => command, "scope" => "source semantic suites; no installed-package qualification inferred"},
      ["rich values and ordered omission compared with independent native calls", "terminal cursor close observed once", "staging, conversion, finalizer, one-use and application factory assertions executed"]}
  end

  defp execute("Q-32", _, _) do
    raise ArgumentError, "source_missing: finite preserved six-example, mixed-language, two-catalog consumer assertion producer; linked matrix cells remain separate"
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
    env = [{"MIX_ENV", "test"}, {"SNAKEBRIDGE_FOUNDATION_ASSERTIONS", report_path},
      {"SNAKEBRIDGE_FOUNDATION_OUTPUT", histories}, {"PYTHONDONTWRITEBYTECODE", "1"}]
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
    receipt = Command.run(Host.tool!(host, tool), argv, cwd, host["watchdogs"]["tool_ms"], 16_777_216, environment)
    path = Path.join(directory, name <> ".log")
    File.write!(path, receipt.output, [:exclusive])
    record = receipt |> Map.delete(:output) |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("cwd", cwd) |> Map.put("output", %{"path" => path, "sha256" => Manifest.hash(receipt.output)})
    Manifest.write!(Path.join(directory, name <> ".command.json"), record)
    true = receipt.status == "passed" and receipt.cleanup == "root_exit_observed" and receipt.exit_code == 0
    record
  end
end
