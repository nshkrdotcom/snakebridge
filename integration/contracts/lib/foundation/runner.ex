defmodule SnakeBridge.Foundation.Runner do
  @moduledoc "Execute fixed owners and validate their concrete receipts without unsupported-positive substitution."
  alias SnakeBridge.Foundation.{Host, Registry, Report}
  alias SnakeBridge.Qualification.{Command, CommandLane, Manifest}
  @project Path.expand("../..", __DIR__)
  @root Path.expand("../..", @project)
  @input_names %{"release" => "release", "diagnostics" => "diagnostics", "saturation" => "saturation",
    "experiment" => "experiments", "reflection_vertical" => "reflection", "platform" => "platform"}

  def run(selection, host_path, output) do
    true = Path.type(output) == :absolute and not File.exists?(output)
    routed = Manifest.json!(host_path)
    output = Manifest.outside!(output, Enum.map(routed["repositories"], fn {_, r} -> r["root"] end))
    Command.audit_root!(Path.join(Path.expand(output), "commands"))
    host = Host.read!(host_path)
    Host.verify_history!(host)
    spec = Registry.required!()
    rows = Registry.select!(selection, host, spec)
    true = rows != []
    output = Manifest.outside!(output, Enum.map(host["repositories"], fn {_, r} -> r["root"] end))
    File.mkdir_p!(output)
    File.write!(Path.join(output, "host.json"), Manifest.bytes!(host_path), [:exclusive])
    File.mkdir!(Path.join(output, "source-inventories"))
    for {name, repository} <- host["repositories"] do
      File.write!(Path.join([output, "source-inventories", name <> ".json"]),
        Manifest.bytes!(repository["source_manifest"]["path"]), [:exclusive])
    end
    tool_observations = Host.verify_tools!(host, output)
    sources = Map.new(host["repositories"], fn {name, r} -> {name, r["source_sha256"]} end)
    revisions = Map.new(host["repositories"], fn {name, r} -> {name, r["head"]} end)
    context = %{host: host, host_path: Path.expand(host_path), output: output, source_identity: sources}
    {results, _cache} = Enum.map_reduce(rows, %{}, fn row, cache ->
      {result, next} = execute(row, context, cache)
      if get_in(result, ["cleanup", "state"]) in ~w(retained unresolved),
        do: CommandLane.halt!("original fixture obligations retained for " <> row["id"])
      {result, next}
    end)
    source_observations = Host.observe_sources!(host)
    report = Report.seal(%{"schema" => "snakebridge.foundation.results/1", "selection" => selection,
      "required_sha256" => Registry.digest(), "host_manifest_sha256" => Manifest.hash(Manifest.bytes!(host_path)),
      "source_identity" => sources, "source_revisions" => revisions, "source_observations" => source_observations, "host" => Host.identity(host),
      "seed" => host["seed"], "tool_observations" => tool_observations,
      "results" => results, "state" => Report.state(results), "scope" => spec["result_scope"]})
    Report.valid!(report, spec, output)
    Manifest.write!(Path.join(output, "results.json"), report)
    report
  end

  defp execute(row, context, cache) do
    started = System.monotonic_time(:millisecond)
    base = %{"coordinate" => row, "status" => "executed_failed", "reason" => "fixture did not return",
      "witnesses" => [], "commands" => [], "evidence" => [], "procedure" => %{}, "observations" => %{},
      "cleanup" => %{"state" => "not_started", "original_obligations" => []},
      "timing" => %{"started_monotonic_ms" => started, "finished_monotonic_ms" => started}}
    if CommandLane.snapshot().fenced do
      {Map.merge(base, %{"reason" => "not executed: original command or fixture obligation fenced this VM generation"}), cache}
    else
      if not Registry.applicable?(row, context.host) do
      {Map.merge(base, %{"status" => "awaiting_host", "reason" => "requires its actual native target and declared two-host routes"}), cache}
    else
      try do
        {evidence, cache} = owner(row, context, cache)
        actual = Map.merge(base, evidence)
        actual = Map.put(actual, "timing", %{"started_monotonic_ms" => started,
          "finished_monotonic_ms" => System.monotonic_time(:millisecond)})
        {actual, cache}
      rescue
        error ->
          {base |> Map.merge(failed_evidence(context, row)) |> Map.merge(%{"reason" => String.slice(Exception.message(error), 0, 1024),
            "timing" => %{"started_monotonic_ms" => started, "finished_monotonic_ms" => System.monotonic_time(:millisecond)}}), cache}
      catch
        :throw, {state, reason} when state in [:awaiting_host, :source_missing] ->
          status = if state == :awaiting_host, do: "awaiting_host", else: "executed_failed"
          {Map.merge(base, %{"status" => status, "reason" => to_string(state) <> ": " <> reason,
            "timing" => %{"started_monotonic_ms" => started, "finished_monotonic_ms" => System.monotonic_time(:millisecond)}}), cache}
      end
      end
    end
  end

  defp owner(%{"owner" => "delivery"} = row, ctx, cache) do
    inputs = Host.input!(ctx.host, "delivery_inputs")
    engineering = Map.fetch!(inputs, "engineering")
    source = Path.join(engineering, "TOOLS/verify_delivery.py")
    root = directory(ctx, row["id"])
    result_path = Path.join(root, "gate.json")
    {command, _} = command!(ctx, "python", [source, "--case", row["case_id"], "--inputs",
      ctx.host["inputs"]["delivery_inputs"]["path"], "--output", result_path], engineering, root)
    report = Manifest.json!(result_path)
    true = report["schema"] == "snake.foundation.delivery-gate/1" and report["status"] == "executed_passed"
    {passed(row, [command], [Report.artifact(result_path, ctx.output)], report, "not_owned"), cache}
  end

  defp owner(%{"owner" => "pit"} = row, ctx, cache) do
    input = ctx.host["inputs"]["pit_host"] || throw({:awaiting_host, "Pit owner host manifest required"})
    Manifest.verify!(input)
    manifest = Manifest.json!(input["path"])
    true = manifest["target"] == ctx.host["target"] and manifest["seed"] == ctx.host["seed"]
    cwd = Path.join(ctx.host["repositories"]["snakepit"]["root"], "integration/contracts")
    root = directory(ctx, row["id"])
    repository = ctx.host["repositories"]["snakepit"]
      |> Map.update!("source_manifest", fn pin ->
        Map.put(pin, "bytes", byte_size(Manifest.bytes!(pin["path"])))
      end)
    true = Map.get(manifest, "repository", repository) == repository
    owner_host = Manifest.write!(Path.join(root, "owner-host.json"), Map.put(manifest, "repository", repository))
    child = Path.join(root, "owner")
    {command, _} = command!(ctx, "mix", ["snakepit.qualify", "run", "--case", row["case_id"],
      "--host-manifest", owner_host, "--output", child], cwd, root)
    report_path = Path.join(child, "results.json")
    report = Manifest.json!(report_path)
    true = report["schema"] == "snakepit.foundation.results/1" and report["state"] == "executed_passed"
    true = report["selection"] == row["case_id"] and report["target"] == ctx.host["target"]
    true = report["qualified"] == true and report["host_manifest_sha256"] == Manifest.hash(Manifest.bytes!(owner_host))
    true = report["source_identity"] == ctx.source_identity["snakepit"]
    [result] = report["results"]
    true = result["case_id"] == row["case_id"] and result["state"] == "executed_passed"
    true = Enum.sort(result["witnesses"]) == Enum.sort(row["witnesses"])
    true = result["commands"] != [] and result["assertion_reports"] != []
    for artifact <- result["assertion_reports"] do
      bytes = Manifest.bytes!(artifact["path"])
      true = Manifest.hash(bytes) == artifact["sha256"]
      assertions = Manifest.decode!(bytes)
      Manifest.exact!(assertions, ~w(schema tests failures skipped witnesses case_ids properties seed resource_ownership))
      true = assertions["schema"] == "snakepit.foundation.assertions/1" and assertions["failures"] == 0 and assertions["skipped"] == 0
      ownership = assertions["resource_ownership"]
      Manifest.exact!(ownership, ~w(state capacity charged records))
      true = ownership == %{"state" => "clear", "capacity" => 4, "charged" => 0, "records" => []}
      true = assertions["seed"] == ctx.host["seed"] and is_integer(assertions["tests"]) and assertions["tests"] > 0
      true = length(assertions["case_ids"]) == assertions["tests"] and Enum.uniq(assertions["case_ids"]) == assertions["case_ids"]
      true = Enum.sort(assertions["witnesses"]) == Enum.sort(row["witnesses"])
      properties = if row["case_id"] == "Q-10", do: [
        %{"family" => "Pit.P1", "max_runs" => 100, "history_min" => 1, "history_max" => 20},
        %{"family" => "Pit.P2", "max_runs" => 20, "contenders_min" => 1, "contenders_max" => 4}], else: []
      true = Enum.sort(assertions["properties"]) == Enum.sort(properties)
    end
    observations = %{"owner_report" => report, "original_owner_host" => input,
      "effective_owner_host" => Report.artifact(owner_host, ctx.output)}
    {passed(row, [command], [Report.artifact(report_path, ctx.output), Report.artifact(owner_host, ctx.output)], observations, "not_owned"), cache}
  end

  defp owner(%{"owner" => "vertical"} = row, ctx, cache) do
    if row["route"] == "remote" and row["custody"] == "direct" do
      if not Code.ensure_loaded?(SubRemote) or not function_exported?(SubRemote, :spawn_async, 5),
        do: throw({:source_missing, "actual Remote Direct SubRemote.spawn_async/5 owner"})
    end
    key = Manifest.canonical(Map.drop(row, ~w(id case_id witnesses)))
    case cache do
      %{^key => value} -> {Map.put(value, "witnesses", row["witnesses"]), cache}
      _ ->
        true = Map.has_key?(ctx.host["cells"], row["id"]) or throw({:awaiting_host, "actual installed cell/profile absent"})
        _ = Host.input!(ctx.host, "artifact_inputs")
        root = directory(ctx, row["id"])
        selected = Manifest.write!(Path.join(root, "coordinate.json"), row)
        result_path = Path.join(root, "assertions.json")
        source = Path.join(@project, "fixtures/foundation/matrix.exs")
        {command, _} = command!(ctx, "mix", ["run", "--no-start", source, "--host", ctx.host_path,
          "--coordinate", selected, "--output", result_path], @project, root)
        result = Manifest.json!(result_path)
        validate_fixture!(result, row, ctx)
        value = fixture_passed(row, command, result_path, result, ctx)
        {value, Map.put(cache, key, value)}
    end
  end

  defp owner(%{"owner" => "packages"} = row, ctx, cache) do
    key = "DIST-C05"
    {report, command, report_path, cache} = case cache do
      %{^key => {report, command, path}} -> {report, command, path, cache}
      _ ->
        input = Host.input!(ctx.host, "packages")
        Manifest.exact!(input, ~w(artifacts results repositories))
        Manifest.verify!(input["artifacts"])
        Manifest.verify!(input["results"])
        true = Path.type(input["repositories"]) == :absolute
        for {name, repository} <- ctx.host["repositories"] do
          true = Path.expand(Path.join(input["repositories"], name)) == Path.expand(repository["root"])
        end
        root = directory(ctx, key)
        cwd = Path.join(ctx.host["repositories"]["snakepit"]["root"], "integration/contracts")
        {command, output} = command!(ctx, "mix", ["snakepit.packages", "check-result", "--artifacts", input["artifacts"]["path"],
          "--results", input["results"]["path"], "--repositories", input["repositories"]], cwd, root)
        joined = last_json!(output)
        true = joined["schema"] == "snake.packages.result-check/1" and joined["state"] == "recorded_execution_verified"
        path = Path.join(root, "worker-results.json")
        File.write!(path, Manifest.bytes!(input["results"]["path"]), [:exclusive])
        artifacts = Manifest.json!(input["artifacts"]["path"])
        true = artifacts["state"] == "packaged_not_verified"
        true = Map.new(artifacts["source_identities"], fn {name, source} -> {name, source["source_sha256"]} end) == ctx.source_identity
        report = Manifest.json!(path)
        true = report["schema"] == "snake.packages.results/1" and report["state"] == "executed_passed"
        true = report["artifacts_sha256"] == input["artifacts"]["sha256"]
        true = report["native"]["target"] == ctx.host["target"]
        {report, command, path, Map.put(cache, key, {report, command, path})}
    end
    selected = Enum.filter(report["results"], &(&1["graph"] == row["graph"]))
    [graph] = selected
    true = graph["state"] == "executed_passed"
    observations = %{"recorded_worker_graph" => graph, "source_revalidated" => true, "worker_reexecuted" => false}
    {passed(row, [command], [Report.artifact(report_path, ctx.output)], observations, "not_owned"), cache}
  end

  defp owner(%{"owner" => "ffi"} = row, ctx, cache) do
    input = Host.input!(ctx.host, "ffi_results")
    Manifest.exact!(input, ~w(directory inventory_sha256))
    true = Manifest.hash(Manifest.canonical(Manifest.tree!(input["directory"]))) == input["inventory_sha256"]
    root = directory(ctx, row["id"])
    {command, output} = command!(ctx, "mix", ["snakebridge.qualify", "verify", "--results", input["directory"],
      "--require-hosts", "linux,windows", "--require-batches", "1,2"], @project, root)
    aggregate = last_json!(output)
    true = aggregate["schema"] == "snakebridge.ffi.aggregate/1" and aggregate["state"] == "passed"
    [cell] = Enum.filter(aggregate["cells"], &(&1["host"] == row["host"] and &1["language"] == row["language"] and &1["batch"] == row["batch"]))
    true = cell["state"] == "passed" and cell["selection_denominator"] == 10 and cell["positive_denominator"] == 20 and cell["negative_denominator"] == 10
    path = Manifest.write!(Path.join(root, "aggregate.json"), aggregate)
    {passed(row, [command], [Report.artifact(path, ctx.output)], cell, "not_owned"), cache}
  end

  defp owner(%{"owner" => "installer"} = row, ctx, cache) do
    inputs = Host.input!(ctx.host, "delivery_inputs")
    engineering = inputs["engineering"]
    root = directory(ctx, row["id"])
    native = if ctx.host["os"] == "windows", do: "windows_replacement_test.exs", else: "linux_replacement_test.exs"
    names = ["replacement_test.exs", "archive_test.exs", "process_crash_test.exs", native]
    commands = for name <- names do
      path = Path.join([engineering, "TOOLS/test", name])
      true = File.regular?(path)
      {command, output} = command!(ctx, "elixir", [path], engineering, root)
      true = Regex.match?(~r/[1-9][0-9]* tests?, 0 failures/, output)
      false = Regex.match?(~r/[1-9][0-9]* (skipped|excluded)/, output)
      command
    end
    observed = %{"native" => ctx.host["target"], "source_fixtures" => names, "executed" => length(commands)}
    path = Manifest.write!(Path.join(root, "assertions.json"), observed)
    {passed(row, commands, [Report.artifact(path, ctx.output)], observed, "complete"), cache}
  end

  defp owner(%{"owner" => owner} = row, ctx, cache) when owner in ~w(authoring semantics reflection consumers) do
    root = directory(ctx, row["id"])
    suite = Path.join(@project, "fixtures/foundation/suites.exs")
    if not File.regular?(suite), do: throw({:source_missing, "required Bridge suite producer fixtures/foundation/suites.exs"})
    result_path = Path.join(root, "assertions.json")
    {command, _} = command!(ctx, "mix", ["run", "--no-start", suite, "--case", row["case_id"],
      "--host", ctx.host_path, "--output", result_path], @project, root)
    report = Manifest.json!(result_path)
    validate_fixture!(report, row, ctx)
    {fixture_passed(row, command, result_path, report, ctx), cache}
  end

  defp owner(%{"owner" => "sub"} = row, ctx, cache) do
    # The legacy --routine/full exit code cannot establish these finite cases.
    # The native owner must emit its actual consumed assertion set.
    source = Path.join(ctx.host["repositories"]["sub"]["root"], "scripts/foundation.exs")
    if not File.regular?(source), do: throw({:source_missing, "Sub finite foundation assertion producer scripts/foundation.exs"})
    input = ctx.host["inputs"]["sub_host"] || throw({:awaiting_host, "actual Sub host manifest absent"})
    Manifest.verify!(input)
    root = directory(ctx, row["id"])
    result_path = Path.join(root, "assertions.json")
    {command, _} = command!(ctx, "mix", ["run", "--no-start", source, "--case", row["case_id"],
      "--host", input["path"], "--output", result_path], ctx.host["repositories"]["sub"]["root"], root)
    report = Manifest.json!(result_path)
    validate_fixture!(report, row, ctx)
    {fixture_passed(row, command, result_path, report, ctx), cache}
  end

  defp owner(row, ctx, cache) do
    # Source-owned finite fixtures, never arbitrary commands supplied by a host.
    source = Path.join(@project, "fixtures/foundation/" <> row["owner"] <> ".exs")
    if not File.regular?(source), do: throw({:source_missing, "required producer " <> Path.relative_to(source, @root)})
    name = @input_names[row["owner"]]
    if name, do: Host.input!(ctx.host, name)
    root = directory(ctx, row["id"])
    result_path = Path.join(root, "assertions.json")
    coordinate = Manifest.write!(Path.join(root, "coordinate.json"), row)
    {command, _} = command!(ctx, "mix", ["run", "--no-start", source, "--case", row["case_id"],
      "--coordinate", coordinate, "--host", ctx.host_path, "--output", result_path], @project, root)
    report = Manifest.json!(result_path)
    validate_fixture!(report, row, ctx)
    {fixture_passed(row, command, result_path, report, ctx), cache}
  end

  def validate_fixture!(report, row, ctx) do
    Manifest.exact!(report, ~w(schema case_id target state witnesses observations cleanup barriers source_identity seed))
    true = report["schema"] == "snakebridge.foundation.assertions/1" and report["state"] == "executed_passed"
    true = report["case_id"] == row["case_id"] and report["target"] == ctx.host["target"] and report["seed"] == ctx.host["seed"]
    true = report["source_identity"] == ctx.source_identity
    true = Enum.sort(report["witnesses"]) == Enum.sort(row["witnesses"])
    true = Enum.uniq(report["witnesses"]) == report["witnesses"]
    true = report["cleanup"] in ~w(complete not_owned retained) and is_map(report["observations"])
    obligations = Map.get(report["observations"], "original_obligations", [])
    true = is_list(obligations) and length(obligations) <= 128
    true = if report["cleanup"] == "retained", do: obligations != [], else: obligations == []
    true = is_list(report["barriers"]) and length(report["barriers"]) <= 128
    report
  end
  defp fixture_passed(row, command, path, report, ctx) do
    value = passed(row, [command], [Report.artifact(path, ctx.output)], report["observations"], report["cleanup"])
    value = put_in(value, ["cleanup", "original_obligations"], Map.get(report["observations"], "original_obligations", []))
    put_in(value, ["procedure", "barriers"], report["barriers"])
  end
  defp passed(row, commands, evidence, observations, cleanup) do
    %{"status" => "executed_passed", "reason" => "", "witnesses" => row["witnesses"], "commands" => commands,
      "evidence" => evidence, "observations" => observations,
      "procedure" => %{"executed" => true, "supported" => true, "prerequisites" => "observed"},
      "cleanup" => %{"state" => cleanup, "original_obligations" => []}}
  end
  defp directory(ctx, id) do
    true = Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, id)
    path = Path.join(ctx.output, id)
    File.mkdir_p!(path)
    path
  end
  defp failed_evidence(ctx, row) do
    paths = Path.wildcard(Path.join([ctx.output, row["id"], "command-*.json"]))
    commands = Enum.map(paths, &Manifest.json!/1)
    if commands == [] do
      %{}
    else
      obligations = for command <- commands, command["cleanup"] == "unresolved", do:
        %{"original_os_pid" => command["original_os_pid"], "reason" => command["reason"],
          "release_predicate" => "observe actual owned tool/fixture retirement; timeout or port closure is insufficient"}
      %{"commands" => commands, "evidence" => Enum.map(paths, &Report.artifact(&1, ctx.output)),
        "cleanup" => %{"state" => "unresolved", "original_obligations" => obligations}}
    end
  end
  defp command!(ctx, tool, args, cwd, directory) do
    executable = Host.tool!(ctx.host, tool)
    env = [{"MIX_ENV", "test"}, {"PYTHONDONTWRITEBYTECODE", "1"}]
    receipt = Command.run(executable, args, cwd, ctx.host["watchdogs"]["tool_ms"], 16_777_216, env)
    suffix = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    path = Path.join(directory, "command-" <> suffix <> ".log")
    File.write!(path, receipt.output, [:exclusive])
    record = receipt |> Map.delete(:output) |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("cwd", Path.expand(cwd)) |> Map.put("output", Report.artifact(path, ctx.output))
    Manifest.write!(Path.join(directory, "command-" <> suffix <> ".json"), record)
    if receipt.status != "passed" or receipt.cleanup != "root_exit_observed" do
      CommandLane.halt!("fixture command failed; original child obligations require inspection")
      raise(ArgumentError, "owner command failed; bounded log and original tool ownership receipt retained")
    end
    {record, receipt.output}
  end
  defp last_json!(output), do: output |> String.split("\n", trim: true) |> List.last() |> Manifest.decode!()
end
