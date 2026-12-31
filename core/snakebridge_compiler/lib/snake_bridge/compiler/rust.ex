defmodule SnakeBridge.Compiler.Rust do
  @moduledoc "Static copied-value exports. Input paths are selected by the trusted build."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Identity, Observation, SemanticIR}
  @variants %{"String" => "Text", "bool" => "Bool", "i64" => "Int"}
  @abi "snakebridge.rust/1"

  def generate(
        %{"schema" => "snakebridge.rust.observation/1", "functions" => functions} = obs,
        selections,
        module: module
      )
      when is_map(functions) do
    with true <- Identity.valid_origin?(obs["library_origin"]),
         true <-
           Compiler.module?(module) and
             hd(String.split(module, ".")) not in ["Elixir", "Snakepit", "SnakeBridge"],
         true <- selections != [] and Observation.bounded_list?(selections, 1024),
         {:ok, rows} <- Observation.collect(selections, &select(functions, &1)),
         true <- length(Enum.uniq_by(rows, & &1.name)) == length(rows) do
      rows = Enum.map(rows, &project(&1, obs["library_origin"]))
      emit_plan(module, rows, Identity.digest(obs))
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
         true <-
           Observation.bounded_list?(args, 16) and
             Enum.all?([result | args], &Map.has_key?(@variants, &1)) do
      {:ok,
       %{
         path: path,
         name: name,
         args: args,
         result: result,
         doc: Map.get(functions[path], "doc", "")
       }}
    else
      _ -> {:error, {:unsupported_rust_export, path}}
    end
  end

  def select(_, _), do: {:error, :invalid_selection}

  def project(row, origin) do
    ir = SemanticIR.rust(row, origin)
    %{name: row.name, arity: length(row.args) + 1, doc: row.doc, ir: ir}
  end

  @doc "Emit from selected, validated lowering records; no source observation or selection."
  def emit_plan(module, rows, evidence_id) do
    with :ok <- Compiler.validate_selection(rows), do: emit_unique(module, rows, evidence_id)
  end

  defp emit_unique(module, rows, evidence_id) do
    index = SemanticIR.binding_index(rows)
    authority = Compiler.authority_source(rows)

    rows =
      rows
      |> Enum.sort_by(& &1.name)
      |> Enum.map(fn projection ->
        projection.ir.lowering
        |> Map.from_struct()
        |> Map.merge(SemanticIR.identity(projection.ir))
        |> Map.merge(Map.take(projection, [:name, :doc, :arity]))
      end)

    id = Identity.digest({"snakebridge.rust.generation/3", @abi, module, rows, evidence_id})

    interfaces =
      rows
      |> Enum.map(&%{"operation_id" => &1.operation_id, "interface_hash" => &1.interface_id})
      |> Enum.uniq()
      |> Enum.sort()

    header =
      "  @moduledoc \"Generated Rust exports. Pass a SnakeBridge context as the first argument.\"\n" <>
        authority <>
        "  def __snakebridge_bindings__, do: #{inspect(index, limit: :infinity)}\n" <>
        "  def __snakebridge_interfaces__, do: #{inspect(interfaces, limit: :infinity)}\n" <>
        "  def __snakebridge_generation__, do: #{inspect(id)}\n"

    artifact = Compiler.artifact(module, rows, header, &wrapper/1)

    guest = """
    pub const ABI: &str = "#{@abi}";
    use snakebridge_guest::{Value, DispatchOutcome};
    pub const EXPORTS: &[snakebridge_guest::Export] = &[
    #{Enum.map_join(rows, "\n", &export/1)}
    ];
    fn dispatch(call: snakebridge_guest::Matched) -> DispatchOutcome {
        let (name, interface, args) = call.into_parts();
        let mut args = args.into_iter();
        match (name, interface) {
    #{Enum.map_join(rows, "\n", &arm/1)}
            _ => DispatchOutcome::Rejected("unknown_operation"),
        }
    }
    """

    {:ok,
     %{
       generation_id: id,
       interfaces: interfaces,
       bindings: index,
       elixir: [artifact],
       guest: [%{path: "bindings_#{id}.rs", source: guest}]
     }}
  end

  defp export(row) do
    ~s|    snakebridge_guest::Export::new("#{row.path}", ABI, "#{row.operation_id}", "#{row.interface_id}", "#{row.binding_id}", dispatch),|
  end

  defp wrapper(row) do
    args = Enum.map_join(Enum.with_index(row.args), ", ", fn {_, i} -> "a#{i}" end)

    slots =
      Enum.map_join(Enum.with_index(row.args), ", ", fn {_, i} -> ~s|"arg#{i}" => a#{i}| end)

    params = if args == "", do: "ctx", else: "ctx, " <> args
    ref = Compiler.reference(row)

    doc =
      "`#{row.path}(#{Enum.join(row.args, ", ")}) -> #{row.result}`\n\nReturns a tagged result.\n\n" <>
        row.doc

    types = %{"String" => "String.t()", "i64" => "integer()", "bool" => "boolean()"}
    spec = Enum.map_join(row.args, "", &(", " <> Map.fetch!(types, &1)))

    Compiler.wrapper(
      row.name,
      params,
      spec,
      Map.fetch!(types, row.result),
      doc,
      "SnakeBridge.Runtime.call(ctx, #{inspect(ref)}, %{#{slots}}, :copy)"
    )
  end

  defp arm(row) do
    params = Enum.with_index(row.args)

    extract =
      Enum.map_join(params, "\n", fn {type, i} ->
        "            let Some(Value::#{@variants[type]}(a#{i})) = args.next() else { return DispatchOutcome::Rejected(\"invalid_argument\"); };"
      end)

    args = Enum.map_join(params, ", ", fn {_, i} -> "a#{i}" end)

    """
            ("#{row.operation_id}", "#{row.interface_id}") => {
    #{extract}
                if args.next().is_some() { return DispatchOutcome::Rejected("invalid_arity"); }
                let f: fn(#{Enum.join(row.args, ", ")}) -> #{row.result} = #{row.path};
                DispatchOutcome::Completed(Ok(Value::#{@variants[row.result]}(f(#{args}))))
            },
    """
  end
end
