defmodule SnakeBridge.Qualification.Results do
  @moduledoc false
  alias SnakeBridge.Qualification.Manifest
  @languages ~w(python rust)
  def seal(record) do
    record = Map.delete(record, "receipt_sha256")
    Map.put(record, "receipt_sha256", Manifest.hash(Manifest.canonical(record)))
  end

  def valid!(record) do
    Manifest.exact!(
      record,
      ~w(schema receipt_sha256 frozen_id batch host target seed selector_context source_identity families)
    )

    true = record["schema"] == "snakebridge.ffi.results/1"
    true = Manifest.digest?(record["frozen_id"]) and Manifest.digest?(record["source_identity"])

    true =
      is_integer(record["seed"]) and record["seed"] >= 0 and
        Manifest.id?(record["selector_context"])

    true = record["receipt_sha256"] == seal(record)["receipt_sha256"]
    true = record["host"] in ~w(linux windows) and record["batch"] in [1, 2]

    targets =
      if record["host"] == "linux",
        do: ~w(x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu),
        else: ~w(x86_64-pc-windows-msvc aarch64-pc-windows-msvc)

    true = record["target"] in targets
    true = is_list(record["families"]) and length(record["families"]) == 20

    for language <- @languages do
      families = Enum.filter(record["families"], &(&1["language"] == language))
      true = length(families) == 10
      true = length(Enum.uniq_by(families, & &1["upstream_family"])) == 10
      Enum.each(families, &family!/1)
    end

    record
  end

  defp family!(family) do
    Manifest.exact!(family, ~w(language family upstream_family package_sha256 cases))
    true = Manifest.id?(family["family"]) and Manifest.id?(family["upstream_family"])
    true = family["language"] in @languages and Manifest.digest?(family["package_sha256"])
    cases = family["cases"]

    true =
      is_list(cases) and
        Enum.sort(Enum.map(cases, & &1["role"])) == ~w(declared negative selection_only)

    for c <- cases do
      Manifest.exact!(
        c,
        ~w(id role case_sha256 expected_reason expected_stage status hard_failure stages observed)
      )

      true = Manifest.id?(c["id"])
      true = c["status"] in ~w(passed failed awaiting_host prerequisite_failed)
      true = is_boolean(c["hard_failure"]) and is_list(c["stages"])
      true = Manifest.digest?(c["case_sha256"])

      true =
        Enum.all?(c["stages"], fn s ->
          s["stage"] in ~w(prerequisite oracle observation review generation build seal launch call cleanup integrity) and
            s["status"] in ~w(passed failed refused unknown)
        end)

      if c["status"] == "passed" do
        true = c["hard_failure"] == false and c["stages"] != []
        true = Enum.all?(c["stages"], &(&1["status"] == "passed"))
        phases = Enum.map(c["stages"], & &1["stage"])
        true = hd(phases) == "prerequisite" and List.last(phases) == "integrity"
        true = length(phases) == length(Enum.uniq(phases))
        observed = c["observed"]

        true =
          observed["effect_match"] == true and observed["cleanup"] == "complete" and
            observed["live_objects"] == 0

        if c["role"] == "negative" do
          true = observed["status"] == "refused" and observed["effects"] == 0

          true =
            observed["reason"] == c["expected_reason"] and
              observed["stage"] == c["expected_stage"]

          true = observed["stage"] in phases and "oracle" in phases
        else
          true = observed["status"] == "completed" and observed["value_match"] == true

          true =
            phases ==
              ~w(prerequisite oracle observation review generation build seal launch call cleanup integrity)

          for key <- ~w(native_command guest_command) do
            command = Map.fetch!(observed, key)

            Manifest.exact!(
              command,
              ~w(status reason exit_code cleanup executable_sha256 argv elapsed_ms original_os_pid)
            )

            true = command["status"] == "passed" and command["exit_code"] == 0

            true =
              command["reason"] == "exit" and is_integer(command["elapsed_ms"]) and
                command["elapsed_ms"] >= 0

            true =
              command["cleanup"] == "root_exit_observed" and
                Manifest.digest?(command["executable_sha256"])

            true =
              is_list(command["argv"]) and is_integer(command["original_os_pid"]) and
                command["original_os_pid"] > 0
          end

          true = is_list(observed["artifacts"]) and observed["artifacts"] != []

          for artifact <- observed["artifacts"] do
            Manifest.exact!(artifact, ~w(path bytes sha256))

            true =
              is_binary(artifact["path"]) and byte_size(artifact["path"]) in 1..4096 and
                Path.type(artifact["path"]) == :relative and
                not String.contains?(artifact["path"], ["..", <<0>>])

            true =
              is_integer(artifact["bytes"]) and artifact["bytes"] >= 0 and
                Manifest.digest?(artifact["sha256"])
          end
        end
      end
    end
  end

  def score(families) do
    cases = Enum.flat_map(families, & &1["cases"])
    count = fn role -> Enum.count(cases, &(&1["role"] in role and &1["status"] == "passed")) end

    %{
      "selection_only" => count.(["selection_only"]),
      "positives" => count.(["selection_only", "declared"]),
      "negatives" => count.(["negative"]),
      "hard_failures" => Enum.count(cases, & &1["hard_failure"]),
      "complete_packages" =>
        Enum.count(families, fn f -> Enum.all?(f["cases"], &(&1["status"] == "passed")) end),
      "selection_denominator" => 10,
      "positive_denominator" => 20,
      "negative_denominator" => 10
    }
  end

  def passed?(score),
    do:
      score["selection_only"] >= 9 and score["positives"] >= 18 and score["negatives"] == 10 and
        score["hard_failures"] == 0

  def aggregate(records, hosts, batches) do
    true =
      hosts != [] and Enum.all?(hosts, &(&1 in ~w(linux windows))) and Enum.uniq(hosts) == hosts

    true = batches != [] and Enum.all?(batches, &(&1 in [1, 2])) and Enum.uniq(batches) == batches
    records = Enum.map(records, &valid!/1)
    ids = Enum.uniq(Enum.map(records, & &1["frozen_id"]))
    true = length(ids) <= 1
    true = length(Enum.uniq(Enum.map(records, & &1["source_identity"]))) <= 1

    for batch <- batches do
      same = Enum.filter(records, &(&1["batch"] == batch))
      true = length(Enum.uniq(Enum.map(same, &{&1["seed"], &1["selector_context"]}))) <= 1

      identities =
        Enum.map(same, fn record ->
          Enum.map(record["families"], fn family ->
            {family["language"], family["upstream_family"], family["package_sha256"],
             Enum.map(family["cases"], &{&1["role"], &1["case_sha256"]}) |> Enum.sort()}
          end)
          |> Enum.sort()
        end)

      true = length(Enum.uniq(identities)) <= 1
    end

    cells =
      for host <- hosts, batch <- batches, language <- @languages do
        selected = Enum.filter(records, &(&1["host"] == host and &1["batch"] == batch))

        case selected do
          [] ->
            %{
              "host" => host,
              "batch" => batch,
              "language" => language,
              "state" => "open",
              "reason" => "missing_required_cell"
            }

          [record] ->
            score = score(Enum.filter(record["families"], &(&1["language"] == language)))

            Map.merge(score, %{
              "host" => host,
              "batch" => batch,
              "language" => language,
              "state" => if(passed?(score), do: "passed", else: "failed")
            })

          _ ->
            raise ArgumentError, "duplicate result cell"
        end
      end

    for language <- @languages do
      per_batch =
        for batch <- batches do
          memberships =
            for r <- records,
                r["batch"] == batch,
                do:
                  Enum.filter(r["families"], &(&1["language"] == language))
                  |> Enum.map(& &1["upstream_family"])
                  |> Enum.sort()

          true = length(Enum.uniq(memberships)) <= 1
          {batch, List.first(memberships) || []}
        end

      flattened = Enum.flat_map(per_batch, &elem(&1, 1))
      true = Enum.uniq(flattened) == flattened
    end

    state =
      cond do
        Enum.any?(cells, &(&1["state"] == "failed")) -> "failed"
        Enum.any?(cells, &(&1["state"] == "open")) -> "open"
        true -> "passed"
      end

    %{
      "schema" => "snakebridge.ffi.aggregate/1",
      "state" => state,
      "frozen_id" => List.first(ids),
      "cells" => cells
    }
  end

  def verify_directory(directory, hosts, batches) do
    records =
      Path.wildcard(Path.join(directory, "*.json"))
      |> Enum.flat_map(fn path ->
        case Manifest.json!(path) do
          %{"schema" => "snakebridge.ffi.results/1"} = r -> [r]
          %{"schema" => "snakebridge.ffi.freeze/1"} -> []
          %{"schema" => "snakebridge.ffi.aggregate/1"} -> []
          _ -> raise ArgumentError, "unrecognized qualification result"
        end
      end)

    aggregate(records, hosts, batches)
  end
end
