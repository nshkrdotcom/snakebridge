defmodule SnakeBridge.Compiler.Rust do
  @moduledoc "Static copied-value exports. Input paths are selected by the trusted build."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Artifact, Observation}
  @variants %{"String" => "Text", "bool" => "Bool", "i64" => "Int"}
  @abi "snakebridge.rust/1"

  def generate(%{"schema" => "snakebridge.rust.observation/1", "functions" => functions},
               selections, [module: module]) when is_map(functions) do
    with true <- Compiler.module?(module) and hd(String.split(module, ".")) not in ["Elixir", "Snakepit", "SnakeBridge"],
         true <- selections != [] and Observation.bounded_list?(selections, 1024),
         {:ok, rows} <- Observation.collect(selections, &select(functions, &1)),
         true <- length(Enum.uniq_by(rows, & &1.name)) == length(rows) do
      emit(module, Enum.sort_by(rows, & &1.name))
    else
      false -> {:error, :invalid_or_duplicate_exports}
      error -> error
    end
  end

  def generate(_, _, _), do: {:error, :invalid_rust_input}

  def select(functions, %{path: path, name: name}) do
    with true <- Compiler.name?(name) and is_binary(path) and byte_size(path) <= 512,
         true <- Regex.match?(~r/\A[a-zA-Z_][a-zA-Z0-9_]*(::[a-zA-Z_][a-zA-Z0-9_]*)+\z/, path),
         {:ok, %{"args" => args, "result" => result}} <- Map.fetch(functions, path),
         true <- is_binary(Map.get(functions[path], "doc", "")),
         true <- Observation.bounded_list?(args, 16) and Enum.all?([result | args], &Map.has_key?(@variants, &1)) do
      {:ok, %{path: path, name: name, args: args, result: result, doc: Map.get(functions[path], "doc", "")}}
    else
      _ -> {:error, {:unsupported_rust_export, path}}
    end
  end

  def select(_, _), do: {:error, :invalid_selection}

  defp emit(module, rows) do
    encoded = :erlang.term_to_binary({@abi, Enum.map(rows, &Map.delete(&1, :doc))}, [:deterministic])
    id = :crypto.hash(:sha256, encoded) |> Base.encode16(case: :lower)
    exports = Enum.map(rows, &{&1.name, length(&1.args) + 1})
    source = "defmodule #{module} do\n  @moduledoc \"Generated Rust exports. Pass a SnakeBridge context as the first argument.\"\n" <>
      "  def __snakebridge_generation__, do: #{inspect(id)}\n" <>
      Enum.map_join(rows, "", &wrapper(&1, id)) <> "end\n"
    artifact = %Artifact{module: module, path: Compiler.output_path(module), source: source, exports: exports}
    guest = """
    pub const ABI: &str = "#{@abi}";
    pub const INTERFACE: &str = "#{id}";
    use snakebridge_guest::Value;
    pub const EXPORT: snakebridge_guest::Export =
        snakebridge_guest::Export { interface: INTERFACE, dispatch };
    pub fn dispatch(abi: &str, interface: &str, name: &str, args: Vec<Value>)
        -> Result<Value, &'static str> {
        if abi != ABI || interface != INTERFACE { return Err("wrong_interface"); }
        let mut args = args.into_iter();
        match name {
    #{Enum.map_join(rows, "\n", &arm/1)}
            _ => Err("unknown_operation"),
        }
    }
    """
    {:ok, %{interface: id, elixir: [artifact], guest: [%{path: "bindings_#{id}.rs", source: guest}]}}
  end

  defp wrapper(row, id) do
    args = Enum.map_join(Enum.with_index(row.args), ", ", fn {_, i} -> "a#{i}" end)
    params = if args == "", do: "ctx", else: "ctx, " <> args
    descriptor = %{abi: @abi, generation_id: id, name: row.name, args: row.args, result: row.result}
    doc = "`#{row.path}(#{Enum.join(row.args, ", ")}) -> #{row.result}`\n\nReturns a Snakepit outcome.\n\n" <> row.doc
    types = %{"String" => "String.t()", "i64" => "integer()", "bool" => "boolean()"}
    spec = Enum.map_join(row.args, "", &(", " <> Map.fetch!(types, &1)))
    "  @doc #{inspect(doc, printable_limit: :infinity)}\n" <>
    "  @spec #{row.name}(SnakeBridge.Context.t()#{spec}) :: Snakepit.Core.Outcome.t()\n" <>
    "  def #{row.name}(#{params}) do\n" <>
      "    SnakeBridge.Runtime.invoke(ctx, #{inspect(descriptor)}, [#{args}], %{})\n  end\n"
  end

  defp arm(row) do
    params = Enum.with_index(row.args)
    extract = Enum.map_join(params, "\n", fn {type, i} ->
      "            let Some(Value::#{@variants[type]}(a#{i})) = args.next() else { return Err(\"invalid_argument\"); };"
    end)
    args = Enum.map_join(params, ", ", fn {_, i} -> "a#{i}" end)
    """
            "#{row.name}" => {
    #{extract}
                if args.next().is_some() { return Err("invalid_arity"); }
                let f: fn(#{Enum.join(row.args, ", ")}) -> #{row.result} = #{row.path};
                Ok(Value::#{@variants[row.result]}(f(#{args})))
            },
    """
  end
end
