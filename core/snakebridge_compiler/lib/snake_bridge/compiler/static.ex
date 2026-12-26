defmodule SnakeBridge.Compiler.Static do
  @moduledoc "Deterministic compiler for reviewed unary exports."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Observation, OperationIR}

  @types %{
    "boolean" => "boolean()",
    "i64" => "integer()",
    "float" => "float()",
    "bytes" => "Snakepit.Core.Value.Bytes.t()",
    "string" => "String.t()",
    "list" => "[integer()]",
    "handle" => "Snakepit.Core.Handle.t()"
  }

  def python(module, rows, evidence), do: selected(module, "python", rows, evidence, %{})

  defp selected(module, language, rows, evidence, native) do
    with true <-
           Compiler.module?(module) and
             hd(String.split(module, ".")) not in ["Elixir", "Snakepit", "SnakeBridge"],
         true <- is_map(evidence) and Observation.bounded_list?(rows, 4096) and rows != [],
         {:ok, plan} <-
           Observation.collect(Enum.sort(rows), &project(&1, language, evidence, native)),
         :ok <- Compiler.validate_selection(plan) do
      emit(module, language, plan)
    else
      false -> {:error, :invalid_static_selection}
      error -> error
    end
  end

  defp project([name, library, symbol, input, output], language, evidence, native) do
    {observed, digest} = source(language, name, library, symbol, evidence)

    with :ok <- validate_export(language, name, library, symbol, input, output) do
      cond do
        language == "python" and not python_evidence?(observed, library, symbol, input, output) ->
          {:error, {:invalid_static_evidence, name}}

        language == "python" and observed["signature"] == "unavailable" and
            not observed["accepted"] ->
          {:error, {:unreviewed_signature, name}}

        not (is_binary(digest) and Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)) ->
          {:error, {:invalid_source_digest, name}}

        true ->
          project_ir(language, name, library, symbol, input, output, native, digest)
      end
    end
  end

  defp project(_, _, _, _), do: {:error, :invalid_export}

  defp project_ir(language, name, library, symbol, input, output, native, digest) do
    raw = native[library <> "::" <> symbol]

    errors =
      cond do
        language == "python" -> :python_exception
        fallible?(raw["result"]) -> :foreign_error
        true -> :infallible
      end

    ir = %OperationIR{
      language: if(language == "rust", do: :rust, else: :python),
      origin: %{status: :declared, family: library},
      item: symbol,
      projection: "unary",
      kind: :call,
      abi: "owned/1",
      semantic: %{input: input, output: output, errors: errors},
      lowering: %{
        library: library,
        symbol: symbol,
        args: raw["args"],
        result: raw["result"],
        errors: errors
      }
    }

    {:ok, %{name: name, arity: 2, ir: ir, source: digest}}
  end

  defp source(language, name, library, symbol, evidence) do
    key =
      if language == "rust" and is_binary(library) and is_binary(symbol),
        do: library <> "::" <> symbol,
        else: name

    observed = evidence[key]

    digest =
      if(language == "rust",
        do: observed,
        else: if(is_map(observed), do: observed["source_sha256"])
      )

    {observed, digest}
  end

  defp validate_export(language, name, library, symbol, input, output) do
    plain = ~r/\A[a-z][a-z0-9_]*\z/

    callable =
      if language == "python", do: ~r/\A(?:[A-Z][A-Za-z0-9_]*\.)?[a-z][a-z0-9_]*\z/, else: plain

    cond do
      not Compiler.name?(name) ->
        {:error, :invalid_export_name}

      not (is_binary(library) and byte_size(library) <= 256 and Regex.match?(plain, library) and
             is_binary(symbol) and byte_size(symbol) <= 256 and Regex.match?(callable, symbol)) ->
        {:error, {:invalid_symbol, name}}

      not (Map.has_key?(@types, input) and Map.has_key?(@types, output)) ->
        {:error, {:unsupported_type, name}}

      input == "handle" and output == "handle" ->
        {:error, {:unsupported_resource_policy, name}}

      true ->
        :ok
    end
  end

  defp python_evidence?(evidence, library, symbol, input, output) when is_map(evidence) do
    Enum.sort(Map.keys(evidence)) == ~w(accepted callable declared signature source_sha256) and
      evidence["callable"] == %{"module" => library, "path" => String.split(symbol, ".")} and
      evidence["declared"] == %{"input" => input, "output" => output} and
      evidence["signature"] in ["observed", "unavailable"] and is_boolean(evidence["accepted"]) and
      (evidence["signature"] != "observed" or evidence["accepted"])
  end

  defp python_evidence?(_, _, _, _, _), do: false

  defp emit(module, language, plan) do
    entries =
      for %{name: name, ir: ir, source: digest} <- plan do
        identity = OperationIR.identity(ir)

        %{
          "name" => name,
          "source_sha256" => digest,
          "library" => ir.origin.family,
          "symbol" => ir.item,
          "input" => ir.semantic.input,
          "output" => ir.semantic.output,
          "language" => language,
          "binding_id" => identity.binding_id,
          "ref" => Compiler.reference(identity)
        }
      end

    exports = JSON.encode!(entries)

    render = fn %{entry: e} ->
      mode = if e["output"] == "handle", do: :retain, else: :copy

      Compiler.wrapper(
        e["name"],
        "ctx, arg",
        ", " <> Map.fetch!(@types, e["input"]),
        Map.fetch!(@types, e["output"]),
        "Call #{e["library"]}.#{e["symbol"]}.",
        "SnakeBridge.Runtime.unary(ctx, #{inspect(e["ref"])}, arg, #{inspect(mode)})"
      )
    end

    rows = Enum.map(entries, &%{name: &1["name"], arity: 2, entry: &1})
    header = "def digest(), do: " <> inspect(hash(exports))
    artifact = Compiler.artifact(module, rows, header, render)
    {IO.iodata_to_binary(Code.format_string!(artifact.source)), exports}
  end

  defp hash(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  @rust %{
    "i64" => "i64",
    "bool" => "boolean",
    "f64" => "float",
    "String" => "string",
    "Vec<u8>" => "bytes",
    "Vec<i64>" => "list",
    "Result<i64,String>" => "i64",
    "Result<Vec<u8>,String>" => "bytes"
  }

  defp fallible?("Result<" <> _), do: true
  defp fallible?(_), do: false

  def rust(module, functions, policies)
      when is_map(functions) and is_map(policies) and map_size(functions) in 1..4096 do
    with true <- Enum.all?(Map.keys(policies), &Map.has_key?(functions, &1)),
         {:ok, rows} <- Observation.collect(Enum.sort(functions), &rust_row(&1, policies)),
         evidence =
           Map.new(functions, fn {path, f} ->
             {path, f["source_sha256"]}
           end),
         {source, exports} when is_binary(source) <-
           selected(module, "rust", rows, evidence, functions) do
      {source, exports, dispatch(exports, functions)}
    else
      false -> {:error, :unknown_resource_policy}
      error -> error
    end
  end

  def rust(_, _, _), do: {:error, :invalid_rust_input}

  defp rust_row(
         {path, %{"args" => [arg], "result" => result, "hidden" => false, "deprecated" => false}},
         policies
       )
       when is_binary(path) do
    policy = Map.get(policies, path, :copy)

    with [lib, symbol] <- String.split(path, "::"),
         true <-
           not fallible?(arg) and Map.has_key?(@rust, arg) and
             Map.has_key?(@rust, result),
         true <-
           policy == :copy or (policy == :retain and result == "Vec<u8>") or
             (policy == :borrow and arg == "Vec<u8>") do
      {:ok,
       [
         symbol,
         lib,
         symbol,
         if(policy == :borrow, do: "handle", else: @rust[arg]),
         if(policy == :retain, do: "handle", else: @rust[result])
       ]}
    else
      _ -> {:error, {:invalid_rust_binding, path}}
    end
  end

  defp rust_row(_, _), do: {:error, :unsupported_signature}

  defp dispatch(exports, functions) do
    arms =
      for e <- JSON.decode!(exports) do
        path = e["library"] <> "::" <> e["symbol"]
        %{"args" => [input], "result" => out} = functions[path]

        suffix =
          if fallible?(out),
            do: ~s[.map_err(snakepit_guest::HandlerError::Foreign)?],
            else: ""

        """
        Export{retain: #{e["output"] == "handle"},borrow: #{e["input"] == "handle"},name: "#{e["name"]}",operation:"#{e["ref"]["operation_id"]}",interface:"#{e["ref"]["interface_id"]}",
          call: |v,b| #{path}(<#{input}>::read(v,b)?)#{suffix}.write()},
        """
      end

    """
    use snakebridge_guest::linked::{Export,Table,CopyValue};
    static EXPORTS:&[Export]=&[#{arms}];
    fn main()->Result<(), &'static str>{snakepit_guest::serve("#{hash(exports)}",&std::env::args().nth(1).ok_or("deployment")?,Table::new(EXPORTS)?)}
    """
  end
end
