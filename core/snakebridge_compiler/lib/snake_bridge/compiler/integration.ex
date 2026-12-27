defmodule SnakeBridge.Compiler.Integration do
  @moduledoc "Compare stored and live Surface reviews without conflating spelling with semantics."

  @doc "Return only changed review facts, with both values. Accepts a decoded or live review."
  def semantic_diff(before, updated) do
    old = index(before)
    new = index(updated)

    for key <- Enum.sort(Enum.uniq(Map.keys(old) ++ Map.keys(new))),
        old[key] !== new[key] do
      {group, language, library, route, projection} = key

      %{
        group: group,
        language: language,
        library: library,
        route: route,
        projection: projection,
        before: old[key],
        after: new[key]
      }
    end
  end

  defp index(%{libraries: _} = live), do: live |> JSON.encode!() |> JSON.decode!() |> index()

  defp index(%{"libraries" => libraries}) do
    libraries
    |> Enum.flat_map(&facts/1)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {key, rows} -> {key, Enum.sort(rows)} end)
  end

  defp facts(%{"language" => lang, "module" => mod} = report) do
    key = fn group, route, projection -> {group, lang, mod, route, projection} end

    entries =
      for row <- report["entries"] do
        op = row["operation"]
        projection = row["projection"] || op["projection"]
        contract = if op, do: Map.delete(op, "provenance_ref")

        [
          {key.(:operation, row["route"], projection),
           row |> Map.delete("evidence_ref") |> Map.put("operation", contract)},
          {key.(:evidence, row["route"], projection), row["evidence_ref"]}
        ]
      end

    public = for api <- report["public_api"], do: {key.(:public, api["route"], nil), api}

    resolution = report["resolution"]
    units = if is_list(resolution), do: resolution, else: []

    unresolved =
      for unit <- units, item <- unit["unresolved"] || [] do
        {key.(:unresolved, item["public_path"] || item["source"], unit["namespace"]), item}
      end

    build =
      if is_list(resolution), do: Enum.map(units, &Map.delete(&1, "unresolved")), else: resolution

    [
      {key.(:build, nil, nil), build},
      {key.(:documentation, nil, nil), report["docs_id"]},
      {key.(:evidence, nil, nil), report["evidence_id"]},
      {key.(:selection, nil, nil), Map.take(report, ~w(mode coverage blockers identity_encoding))}
    ] ++
      List.flatten(entries) ++ public ++ unresolved
  end
end
