defmodule SnakeBridge.Compiler.Inventory do
  @moduledoc "Pure inventory adapters. Every route retains its evidence and an explicit disposition."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Identity, Rust}

  def read(:python, obs, mod) do
    with {:ok, symbols} <- Compiler.normalize(obs) do
      rows = for symbol <- symbols do
        [package | path] = symbol.identity
        root = length(path) == 1 and symbol.kind != :get and package == Map.get(obs, "root", package)
        selection = %{module: mod, identity: symbol.identity, name: export(path)}
        reason = cond do
          symbol.availability != :observed -> Atom.to_string(symbol.availability)
          symbol.activity in ["async", "stream"] -> "requires_activity_adapter"
          true -> nil
        end
        variants = case symbol.signatures do
          :unknown -> "bounded_dynamic"
          signatures -> Enum.map(signatures, fn sig ->
            params = if sig.parameters == :unknown, do: "unknown", else:
              Enum.map(sig.parameters, fn p ->
                %{name: p.name, passing: to_string(p.kind), type: p.type,
                  presence: if(p.default == :missing, do: "required", else: "omittable")}
              end)
            %{parameters: params, result: sig.returns}
          end)
        end
        form = %{kind: to_string(symbol.kind), signatures: variants,
                 receiver: symbol.kind in [:method, :attr, :set_attr],
                 lowering: "snakebridge.python/2", values: "bounded_dynamic",
                 resource: to_string(symbol.resource), effects: if(is_list(symbol.effects), do: symbol.effects, else: "unknown")}
        form = if is_nil(reason), do: Map.merge(form, Identity.python(symbol)), else: nil
        row(symbol.identity, selection, root, reason, form, symbol.provenance, symbol.doc)
      end
      {:ok, rows}
    end
  end

  def read(:rust, %{"schema" => "snakebridge.rust.observation/1", "functions" => functions} = obs, _)
      when is_map(functions) do
    failures = Map.get(obs, "failures", %{})
    if is_map(failures) and map_size(functions) + map_size(failures) <= 4096 and
       Enum.all?(functions, fn {k, v} -> is_binary(k) and is_map(v) and not Map.has_key?(failures, k) end) and
       Enum.all?(failures, fn {k, v} -> is_binary(k) and is_binary(v) end) do
      rows = for path <- Map.keys(functions) ++ Map.keys(failures) do
        [_crate | segments] = String.split(path, "::")
        selection = %{name: export(segments), path: path}
        evidence = Map.get(functions, path, %{})
        {reason, form} = case Rust.select(functions, selection) do
          {:ok, f} ->
            params = Enum.map(f.args, &%{type: &1, passing: "owned", presence: "required"})
            {nil, Map.merge(Identity.rust(f), %{kind: "call", parameters: params, result: f.result, receiver: false,
                    lowering: "snakebridge.rust/1", values: "copy"})}
          _ -> {Map.get(failures, path, "unsupported_rust_export"), nil}
        end
        root = length(segments) == 1 and evidence["hidden"] != true and evidence["deprecated"] != true
        row(path, selection, root, reason, form, Map.get(obs, "coverage", "recorded"), evidence["doc"])
      end
      {:ok, rows}
    else
      {:error, :invalid_rust_inventory}
    end
  end
  def read(_, _, _), do: {:error, :invalid_inventory}

  defp row(route, selection, root, reason, form, provenance, doc) do
    %{route: route, selection: selection, root: root, reason: reason, form: form,
      provenance: provenance, doc: doc}
  end

  defp export(path) do
    name = Enum.map_join(path, "_", &Macro.underscore/1)
    if Compiler.name?(name), do: name, else: "api_" <> name
  end
end
