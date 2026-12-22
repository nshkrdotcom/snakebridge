defmodule SnakeBridge.Compiler.Linked do
  @moduledoc "Deterministic compiler for reviewed unary exports."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.OperationIR

  @types %{
    "boolean" => "boolean()",
    "i64" => "integer()",
    "float" => "float()",
    "bytes" => "Snakepit.Core.Value.Bytes.t()",
    "string" => "String.t()",
    "list" => "[integer()]",
    "handle" => "Snakepit.Core.Handle.t()"
  }

  def compile(module, language, rows, evidence),
    do: selected(module, language, rows, evidence, %{})

  defp selected(module, language, rows, evidence, native) do
    true =
      Compiler.module?(module) and
        hd(String.split(module, ".")) not in ["Elixir", "Snakepit", "SnakeBridge"]

    true = language in ["python", "rust"] and length(rows) in 1..4096

    plan =
      for [name, library, symbol, input, output] <- Enum.sort(rows) do
        true =
          Compiler.name?(name) and
            Enum.all?([library, symbol], &Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, &1))

        true = Map.has_key?(@types, input) and Map.has_key?(@types, output)
        raw = native[library <> "::" <> symbol]

        errors =
          cond do
            language == "python" -> :python_exception
            raw["result"] == "Result<i64,String>" -> :foreign_error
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

        %{name: name, arity: 2, ir: ir, source: Map.fetch!(evidence, name)}
      end

    true = length(plan) == length(rows)
    :ok = Compiler.validate_selection(plan)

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

    functions =
      for e <- entries do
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

    source =
      ["defmodule " <> module <> " do", "def digest(), do: " <> inspect(hash(exports))] ++
        functions ++ ["end"]

    {IO.iodata_to_binary(Code.format_string!(Enum.join(source, "\n"))), exports}
  end

  defp hash(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  def rust(module, functions, policies) do
    types = %{
      "i64" => "i64",
      "bool" => "boolean",
      "f64" => "float",
      "String" => "string",
      "Vec<u8>" => "bytes",
      "Vec<i64>" => "list",
      "Result<i64,String>" => "i64"
    }

    true = Enum.all?(Map.keys(policies), &Map.has_key?(functions, &1))

    rows =
      for {path,
           %{"args" => [input], "result" => output, "hidden" => false, "deprecated" => false}} <-
            Enum.sort(functions) do
        [lib, symbol] = String.split(path, "::")
        true = input != "Result<i64,String>"
        policy = Map.get(policies, path, :copy)

        true =
          policy == :copy or (policy == :retain and output == "Vec<u8>") or
            (policy == :borrow and input == "Vec<u8>")

        [
          symbol,
          lib,
          symbol,
          if(policy == :borrow, do: "handle", else: Map.fetch!(types, input)),
          if(policy == :retain, do: "handle", else: Map.fetch!(types, output))
        ]
      end

    true = length(rows) == map_size(functions)

    {source, exports} =
      selected(
        module,
        "rust",
        rows,
        Map.new(functions, fn {path, f} ->
          {List.last(String.split(path, "::")), f["source_sha256"]}
        end),
        functions
      )

    arms =
      for e <- JSON.decode!(exports) do
        path = e["library"] <> "::" <> e["symbol"]
        %{"args" => [input], "result" => out} = functions[path]
        suffix = if out == "Result<i64,String>", do: ~s[.map_err(|_| "foreign_error")?], else: ""

        """
        Export{retain: #{e["output"] == "handle"},borrow: #{e["input"] == "handle"},name: "#{e["name"]}",operation:"#{e["ref"]["operation_id"]}",interface:"#{e["ref"]["interface_id"]}",
          call: |v,b| #{path}(<#{input}>::read(v,b)?)#{suffix}.write()},
        """
      end

    code = """
    use snakebridge_guest::linked::{Export,Table,CopyValue};
    static EXPORTS:&[Export]=&[#{arms}];
    fn main()->Result<(), &'static str>{snakepit_guest::serve("#{hash(exports)}",&std::env::args().nth(1).ok_or("deployment")?,Table::new(EXPORTS))}
    """

    {source, exports, code}
  end
end
