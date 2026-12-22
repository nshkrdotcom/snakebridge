defmodule SnakeBridge.Compiler.Linked do
  @moduledoc "Deterministic compiler for reviewed unary exports."
  def compile(module, language, rows, evidence) do
    true = Regex.match?(~r/^[A-Z][A-Za-z0-9]*$/, module)
    true = language in ["python", "rust"]
    true = length(rows) in 1..4096 and Enum.uniq_by(rows, &hd/1) == rows

    entries =
      for [name, library, symbol, input, output] <- Enum.sort(rows) do
        true = Enum.all?([name, library, symbol], &Regex.match?(~r/^[a-z][a-z0-9_]*$/, &1))
        true = Enum.all?([input, output], &(&1 in ~w(i64 bytes list float string handle)))

        entry = %{
          "name" => name,
          "source_sha256" => Map.fetch!(evidence, name),
          "library" => library,
          "symbol" => symbol,
          "input" => input,
          "output" => output,
          "language" => language
        }

        identity =
          SnakeBridge.Compiler.Identity.operation(%{
            language: language,
            origin: %{status: :declared, family: library},
            item: symbol,
            projection: "unary",
            kind: :call,
            semantic: %{input: input, output: output},
            lowering: %{library: library, symbol: symbol},
            abi: "owned/1",
            equivalence: nil
          })

        Map.merge(entry, %{
          "binding_id" => identity.binding_id,
          "ref" => %{
            "operation_id" => identity.operation_id,
            "interface_id" => identity.interface_id
          }
        })
      end

    true = length(entries) == length(rows)
    exports = JSON.encode!(entries)

    functions =
      for e <- entries do
        "@doc " <>
          inspect(
            "Call #{e["library"]}.#{e["symbol"]} with one #{e["input"]} argument. Returns a Core outcome."
          ) <>
          "\ndef " <>
          e["name"] <>
          "(ctx,args,kwargs), do: SnakeBridge.Runtime.unary(ctx," <>
          inspect(e["ref"]) <>
          ",args,kwargs," <> if(e["output"] == "handle", do: ":retain)", else: ":copy)")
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
      compile(
        module,
        "rust",
        rows,
        Map.new(functions, fn {path, f} ->
          {List.last(String.split(path, "::")), f["source_sha256"]}
        end)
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
