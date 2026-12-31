defmodule SnakeBridge.FFIQualificationTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Qualification.{Manifest, Results, Runner}

  test "qualification parsers refuse repeated singletons and fields from another action before effects" do
    for action <- ~w(tools develop freeze) do
      args = ~w(--manifest /actual/input --out /actual/output)
      assert Keyword.keys(Mix.Tasks.Snakebridge.Qualify.parse!(action, args)) == [:manifest, :out]
      for extra <- [~w(--manifest /replacement), ~w(--batch /unrelated), ~w(--out /replacement)] do
        assert_raise MatchError, fn -> Mix.Tasks.Snakebridge.Qualify.parse!(action, args ++ extra) end
      end
    end
    args = ~w(--case Q-28 --host-manifest /actual/host --output /actual/results)
    assert Keyword.keys(Mix.Tasks.Snakebridge.Foundation.parse!("run", args)) == [:case, :host_manifest, :output]
    for extra <- [~w(--host-manifest /replacement), ~w(--output /replacement), ~w(--required /wrong-action)] do
      assert_raise MatchError, fn -> Mix.Tasks.Snakebridge.Foundation.parse!("run", args ++ extra) end
    end
  end

  # Synthetic receipts exercise the verifier only. They are never emitted as
  # execution evidence or accepted as a native/foreign campaign result.
  defp digest(value), do: Manifest.hash(value)
  defp command, do: %{"status" => "passed", "exit_code" => 0, "cleanup" => "root_exit_observed",
    "reason" => "exit", "elapsed_ms" => 1, "original_deadline_ms" => 10,
    "command_id" => "synthetic-verifier", "ownership_directory" => Path.expand(System.tmp_dir!()),
    "output_complete" => true, "root_exit_observed" => true, "owner_down_observed" => true,
    "executable_sha256" => digest("test-tool"), "argv" => ["--case", "verifier-fixture"], "original_os_pid" => 123}
  defp family(language, batch, index) do
    name = "#{language}-#{batch}-#{index}"
    cases = for role <- ~w(selection_only declared negative) do
      negative = role == "negative"
      phases = if negative, do: ~w(prerequisite oracle observation review integrity),
        else: ~w(prerequisite oracle observation review generation build seal launch call cleanup integrity)
      %{"id" => role, "role" => role, "status" => "passed", "hard_failure" => false,
        "case_sha256" => digest(name <> role), "expected_reason" => "unsupported_type", "expected_stage" => "review",
        "stages" => Enum.map(phases, &%{"stage" => &1, "status" => "passed"}),
        "observed" => %{"status" => if(negative, do: "refused", else: "completed"), "effects" => 0,
          "value_match" => true, "effect_match" => true, "cleanup" => "complete", "live_objects" => 0,
          "reason" => "unsupported_type", "stage" => "review", "native_command" => command(),
          "guest_command" => command(), "artifacts" => [%{"path" => "actual.json", "bytes" => 6, "sha256" => digest("actual")} ]}}
    end
    %{"family" => name, "upstream_family" => name, "language" => language,
      "package_sha256" => digest(name), "cases" => cases}
  end
  defp record(host, batch) do
    Results.seal(%{"schema" => "snakebridge.ffi.results/1", "frozen_id" => digest("freeze"),
      "host" => host, "target" => if(host == "linux", do: "x86_64-unknown-linux-gnu", else: "x86_64-pc-windows-msvc"),
      "batch" => batch, "source_identity" => digest("sources"), "seed" => batch,
      "selector_context" => "selector-#{batch}", "families" =>
        for(language <- ~w(python rust), index <- 1..10, do: family(language, batch, index))})
  end
  defp change_case(record, family_index, case_index, fun) do
    families = List.update_at(record["families"], family_index, fn family ->
      Map.update!(family, "cases", &List.update_at(&1, case_index, fun))
    end)
    record |> Map.put("families", families) |> Results.seal()
  end
  defp fail_case(c), do: %{c | "status" => "failed", "stages" => [%{"stage" => "review", "status" => "failed"}]}

  test "exact thresholds retain refused, failed and unavailable positives in denominators" do
    full = record("linux", 1)
    assert Results.valid!(full) == full
    limit = full |> change_case(0, 0, &fail_case/1) |> change_case(1, 1, &fail_case/1)
    score = limit["families"] |> Enum.filter(&(&1["language"] == "python")) |> Results.score()
    assert score["selection_only"] == 9 and score["positives"] == 18 and score["negatives"] == 10
    assert Results.passed?(score)
    failed = change_case(limit, 2, 0, &Map.put(fail_case(&1), "status", "awaiting_host"))
    score = failed["families"] |> Enum.filter(&(&1["language"] == "python")) |> Results.score()
    assert score["selection_denominator"] == 10 and score["positive_denominator"] == 20
    refute Results.passed?(score)
  end

  test "one hard failure or wrong negative defeats otherwise perfect scores" do
    for patch <- [fn c -> Map.put(fail_case(c), "hard_failure", true) end, &fail_case/1] do
      altered = change_case(record("linux", 1), 0, 2, patch)
      score = altered["families"] |> Enum.filter(&(&1["language"] == "python")) |> Results.score()
      refute Results.passed?(score)
    end
  end

  test "empty stages and unsupported positive statuses never become success" do
    for patch <- [fn c -> Map.put(c, "stages", []) end,
        fn c -> put_in(c, ["observed", "cleanup"], "unsupported") end,
        fn c -> put_in(c, ["observed", "guest_command", "exit_code"], 127) end,
        fn c -> put_in(c, ["observed", "native_command", "cleanup"], "unresolved") end,
        fn c -> put_in(c, ["observed", "native_command", "owner_down_observed"], false) end,
        fn c -> put_in(c, ["observed", "guest_command", "output_complete"], false) end] do
      assert_raise MatchError, fn -> Results.valid!(change_case(record("linux", 1), 0, 0, patch)) end
    end
  end

  test "every native language batch cell is independent and mandatory" do
    records = for host <- ~w(linux windows), batch <- [1,2], do: record(host, batch)
    assert Results.aggregate(records, ~w(linux windows), [1,2])["state"] == "passed"
    assert Results.aggregate(tl(records), ~w(linux windows), [1,2])["state"] == "open"
    assert_raise ArgumentError, fn -> Results.aggregate([hd(records) | records], ~w(linux windows), [1,2]) end
    bad = record("windows", 2) |> change_case(10, 2, &fail_case/1)
    assert Results.aggregate(Enum.drop(records, -1) ++ [bad], ~w(linux windows), [1,2])["state"] == "failed"
  end

  test "a host cannot substitute different packages or different cases for the same family" do
    linux = record("linux", 1)
    windows = change_case(record("windows", 1), 0, 0, &Map.put(&1, "case_sha256", digest("different")))
    assert_raise MatchError, fn -> Results.aggregate([linux, windows], ~w(linux windows), [1,2]) end
    changed = put_in(record("windows", 1), ["families", Access.at(0), "package_sha256"], digest("other")) |> Results.seal()
    assert_raise MatchError, fn -> Results.aggregate([linux, changed], ~w(linux windows), [1,2]) end
  end

  test "fresh batches must be disjoint and cannot silently change the implementation freeze" do
    first = record("linux", 1)
    repeated = record("linux", 2) |> Map.put("families", first["families"]) |> Results.seal()
    assert_raise MatchError, fn -> Results.aggregate([first, repeated], ["linux"], [1,2]) end
    changed = record("windows", 1) |> Map.put("frozen_id", digest("tuned")) |> Results.seal()
    assert_raise MatchError, fn -> Results.aggregate([first, changed], ~w(linux windows), [1]) end
  end

  test "receipt changes and duplicate upstream families are rejected" do
    record = record("linux", 1)
    assert_raise MatchError, fn -> Results.valid!(Map.put(record, "seed", 99)) end
    family = hd(record["families"])
    duplicate = record |> Map.update!("families", &List.replace_at(&1, 1, family)) |> Results.seal()
    assert_raise MatchError, fn -> Results.valid!(duplicate) end
  end

  test "typed refusal must have exact reason, phase, no effects and actual clean native oracle" do
    c = %{"role" => "negative", "expected_stage" => "review", "expected_reason" => "unsupported_type"}
    expected = %{"effects" => %{}, "cleanup" => "complete", "live_objects" => 0}
    assert Runner.assess(c, {:refused, "review", "unsupported_type", expected})["status"] == "passed"
    for changed <- [%{expected | "effects" => %{"marker" => "01"}}, %{expected | "live_objects" => 1}, %{expected | "cleanup" => "unresolved"}] do
      assert Runner.assess(c, {:refused, "review", "unsupported_type", changed})["status"] == "failed"
    end
    assert Runner.assess(c, {:refused, "build", "unsupported_type", expected})["status"] == "failed"
    assert Runner.assess(%{c | "role" => "selection_only"}, {:refused, "review", "unsupported_type", expected})["status"] == "failed"
  end
end
