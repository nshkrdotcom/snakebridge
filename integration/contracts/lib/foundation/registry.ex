defmodule SnakeBridge.Foundation.Registry do
  @moduledoc "Finite reviewed qualification coordinates; no discovered-results denominator."
  alias SnakeBridge.Qualification.Manifest
  @file Path.expand("../../qualification/foundation.schema.json", __DIR__)
  @targets ~w(x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-pc-windows-msvc aarch64-pc-windows-msvc)
  @coordinate_keys ~w(id case_id owner witnesses target language route custody interaction carrier variant ownership batch graph host)
  def path, do: @file
  def targets, do: @targets
  def required!(path \\ @file) do
    spec = Manifest.json!(path)
    Manifest.exact!(spec, ~w(schema cases targets coordinates experiments record_fields result_fields evidence_states result_scope))
    true = spec["schema"] == "snakebridge.foundation.required/1"
    true = spec["cases"] == Enum.map(1..32, &("Q-" <> String.pad_leading(Integer.to_string(&1), 2, "0")))
    true = spec["targets"] == @targets
    true = Enum.sort(Map.keys(spec["experiments"])) == ~w(EXP-A EXP-B EXP-C EXP-D EXP-E)
    rows = spec["coordinates"]
    true = is_list(rows) and length(rows) in 1..2048
    true = rows == Enum.sort_by(rows, & &1["id"]) and Enum.uniq_by(rows, & &1["id"]) == rows
    true = Enum.sort(Enum.uniq(Enum.map(rows, & &1["case_id"]))) == spec["cases"]
    for row <- rows do
      Manifest.exact!(row, @coordinate_keys)
      true = row["case_id"] in spec["cases"] and is_list(row["witnesses"]) and row["witnesses"] != []
      true = Enum.uniq(row["witnesses"]) == row["witnesses"] and Enum.all?(row["witnesses"], &Manifest.id?/1)
      true = row["target"] in [nil, "portable" | @targets]
    end
    for case_id <- ~w(Q-05 Q-32) do
      full = Enum.filter(rows, &(&1["case_id"] == case_id and &1["owner"] == "vertical" and &1["variant"] == "full" and &1["carrier"] != "local"))
      true = length(full) == 96
      expected = for t <- @targets, l <- ~w(python rust), r <- ~w(local remote), c <- ~w(direct independent), i <- ~w(managed custody_only hybrid), do: {t,l,r,c,i}
      true = Enum.sort(Enum.map(full, &{&1["target"],&1["language"],&1["route"],&1["custody"],&1["interaction"]})) == Enum.sort(expected)
    end
    true = Enum.count(rows, &(&1["case_id"] == "Q-32" and &1["variant"] == "lean")) == 32
    true = Enum.count(rows, &(&1["case_id"] == "Q-32" and &1["carrier"] == "local")) == 32
    true = Enum.count(rows, &(&1["owner"] == "external")) == 8
    true = Enum.count(rows, &(&1["owner"] == "reflection_vertical")) == 8
    true = Enum.count(rows, &(&1["case_id"] == "Q-26")) == 52
    true = Enum.count(rows, &(&1["case_id"] == "Q-24")) == 8
    # The checked-in requirement file is a closed source artifact, not a caller DSL.
    if Path.expand(path) != @file, do: true = spec == Manifest.json!(@file)
    spec
  end
  def digest, do: Manifest.hash(Manifest.bytes!(@file))
  def experiment_coordinates(spec \\ required!()) do
    for target <- @targets, name <- Enum.sort(Map.keys(spec["experiments"])) do
      experiment_coordinate(name, target, spec["experiments"][name])
    end
  end
  defp experiment_coordinate(name, target, experiment) do
    %{"id" => name <> "." <> target, "case_id" => name, "owner" => "experiment",
      "witnesses" => experiment["witnesses"], "target" => target,
      "language" => nil, "route" => nil, "custody" => nil, "interaction" => nil,
      "carrier" => nil, "variant" => nil, "ownership" => nil, "batch" => nil, "graph" => nil, "host" => nil}
  end
  def select!(selection, host, spec \\ required!()) do
    cond do
      selection == "all" ->
        # Four native runs compose one complete matrix without repeating the
        # portable gates or the architecture-independent blind host cells.
        Enum.filter(spec["coordinates"] ++ experiment_coordinates(spec), fn row ->
          applicable?(row, host) and case row["target"] do
            "portable" -> host["target"] == hd(@targets)
            nil -> String.starts_with?(host["target"], "x86_64-")
            _ -> true
          end
        end)
      selection in spec["cases"] ->
        Enum.filter(spec["coordinates"], &(&1["case_id"] == selection and applicable?(&1,host)))
      Map.has_key?(spec["experiments"], selection) ->
        experiment = spec["experiments"][selection]
        [experiment_coordinate(selection, host["target"], experiment)]
      true -> raise ArgumentError, "unknown finite qualification selector"
    end
  end
  def applicable?(row, host), do: row["target"] in [nil,"portable",host["target"]] and row["host"] in [nil,host["os"]]
end
