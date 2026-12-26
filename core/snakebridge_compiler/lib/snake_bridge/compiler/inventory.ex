defmodule SnakeBridge.Compiler.Inventory do
  @moduledoc "Pure inventory adapters. Every route retains its evidence and an explicit disposition."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.Rust

  def python(obs, mod) do
    with {:ok, symbols} <- Compiler.normalize(obs) do
      rows =
        for symbol <- symbols do
          python_row(symbol, obs, mod)
        end

      {:ok, rows}
    end
  end

  defp python_row(symbol, obs, mod) do
    [package | path] = symbol.identity

    root =
      length(path) == 1 and symbol.kind != :get and package == Map.get(obs, "root", package)

    selection = %{module: mod, identity: symbol.identity, name: export(path)}

    reason =
      cond do
        symbol.availability != :observed -> Atom.to_string(symbol.availability)
        symbol.activity in ["async", "stream"] -> "requires_activity_adapter"
        symbol.kind in [:method, :attr, :set_attr] -> "contract_receiver_profile_deferred"
        true -> nil
      end

    {reason, projection} =
      python_projection(reason, symbol, mod, selection, obs)

    row(symbol.identity, selection, root, reason, symbol.provenance, symbol.doc, projection)
  end

  defp python_projection(reason, symbol, mod, selection, obs) do
    if is_nil(reason) do
      case Compiler.project_python(symbol, mod, selection.name, obs["library_origin"]) do
        {:ok, binding} -> {nil, binding}
        _ -> {"unsupported_projection", nil}
      end
    else
      {reason, nil}
    end
  end

  def rust(%{"schema" => "snakebridge.rust.observation/1", "functions" => functions} = obs, _)
      when is_map(functions) do
    failures = Map.get(obs, "failures", %{})

    if is_map(failures) and map_size(functions) + map_size(failures) <= 4096 and
         Enum.all?(functions, fn {k, v} ->
           is_binary(k) and is_map(v) and not Map.has_key?(failures, k)
         end) and
         Enum.all?(failures, fn {k, v} -> is_binary(k) and is_binary(v) end) do
      rows =
        for path <- Map.keys(functions) ++ Map.keys(failures) do
          rust_row(path, functions, failures, obs)
        end

      {:ok, rows}
    else
      {:error, :invalid_rust_inventory}
    end
  end

  def rust(_, _), do: {:error, :invalid_inventory}

  defp rust_row(path, functions, failures, obs) do
    [_crate | segments] = String.split(path, "::")
    selection = %{name: export(segments), path: path}
    evidence = Map.get(functions, path, %{})

    {reason, projection} =
      case Rust.select(functions, selection) do
        {:ok, f} ->
          projected = Rust.project(f, obs["library_origin"])
          {nil, projected}

        _ ->
          {Map.get(failures, path, "unsupported_rust_export"), nil}
      end

    root =
      length(segments) == 1 and evidence["hidden"] != true and
        evidence["deprecated"] != true

    row(
      path,
      selection,
      root,
      reason,
      Map.get(obs, "coverage", "recorded"),
      evidence["doc"],
      projection
    )
  end

  defp row(route, selection, root, reason, provenance, doc, projection) do
    %{
      route: route,
      selection: selection,
      root: root,
      reason: reason,
      provenance: provenance,
      doc: doc,
      projection: projection
    }
  end

  defp export(path) do
    name = Enum.map_join(path, "_", &Macro.underscore/1)
    if Compiler.name?(name), do: name, else: "api_" <> name
  end
end
