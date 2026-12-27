defmodule SnakeBridge.ReviewContractTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.Static

  defp observation(module, path) do
    %{
      "identity" => [module | path],
      "route" => %{"module" => module, "path" => path},
      "kind" => "call",
      "provenance" => %{"source" => "reviewed"},
      "signatures" => "unknown"
    }
  end

  defp normalize(symbol),
    do: Compiler.normalize(%{"schema" => "snakebridge.observation/2", "symbols" => [symbol]})

  defp evidence([_, library, symbol, input, output], status \\ "observed", accepted \\ true) do
    %{
      "source_sha256" => String.duplicate("a", 64),
      "callable" => %{"module" => library, "path" => [symbol]},
      "declared" => %{"input" => input, "output" => output},
      "signature" => status,
      "accepted" => accepted
    }
  end

  test "reviewed import module and attribute path are explicit and identity-bound" do
    symbol = observation("urllib.parse", ["quote"])
    assert {:ok, [record]} = normalize(symbol)

    assert {:error, :invalid_selection} =
             Compiler.project_python(record, "Reviewed.Url", "quote", nil)

    assert {:ok, binding} = Compiler.project_python(record, "Reviewed.Url", "url_quote", nil)
    assert binding.ir.lowering.module == "urllib.parse"
    assert binding.ir.lowering.path == ["quote"]
    assert {:error, _} = normalize(Map.delete(symbol, "route"))
    assert {:error, _} = normalize(put_in(symbol["route"]["module"], "urllib"))
    assert {:error, _} = normalize(%{symbol | "identity" => ["urllib", "parse", "quote"]})
    alias_symbol = observation("package.submodule", ["Public", "method"])
    assert {:ok, [record]} = normalize(alias_symbol)
    assert {:ok, binding} = Compiler.project_python(record, "Reviewed.Alias", "call", nil)
    assert binding.ir.lowering.path == ["Public", "method"]
  end

  test "linked Python reconciles partial evidence and accepts its own positional pin" do
    alias Compiler.{LinkedFrontend, Surface}
    route = ["sample", "MixedCase"]

    signature = %{
      "parameters" => [
        %{
          "name" => "x",
          "kind" => "positional_only",
          "type" => "integer",
          "default" => %{"status" => "missing"}
        },
        %{"kind" => "keyword_only", "default" => %{"status" => "present_unknown"}}
      ],
      "returns" => "unknown"
    }

    observed = %{
      "root" => "sample",
      "failures" => [],
      "environment" => %{
        "modules" => [%{"identity" => ["sample"], "content_sha256" => String.duplicate("a", 64)}]
      },
      "symbols" => [
        %{
          "identity" => route,
          "kind" => "call",
          "activity" => "sync",
          "signatures" => [signature]
        }
      ]
    }

    spec = fn input ->
      LinkedFrontend.library(:python, "Reviewed.Sample", [observed], %{
        types: %{route => {input, "string"}}
      })
    end

    library = spec.("i64")
    assert {:ok, plan} = Surface.plan([library])
    assert [%{"name" => "mixed_case"} = pin] = hd(plan.libraries).public_api
    assert {:ok, ^plan} = Surface.plan([Map.put(library, :public_api, [pin])])

    route_key = pin["route"]

    assert {:error, :invalid_selection_rules} =
             Surface.plan([Map.merge(library, %{preferred: [route_key], exclude: [route_key]})])

    assert {:error, :invalid_selection_rules} =
             Surface.plan([Map.put(library, :preferred, [route_key, route_key])])

    assert {:error, :unqualified_mapping} =
             Surface.plan([Map.put(library, :equivalences, %{"missing" => nil})])

    assert {:error, :invalid_public_api} =
             Surface.plan([Map.put(library, :public_api, [%{pin | "route" => "missing"}])])

    assert {:error, :public_api_drift} =
             Surface.plan([Map.put(library, :public_api, [%{pin | "arities" => [3]}])])

    assert {:ok, blocked} = Surface.plan([spec.("bytes")])
    assert [%{reason: "conflicting_type_policy"}] = hd(blocked.libraries).entries
  end

  test "overload resolution uses inputs, and placement changes the binding alone" do
    alias Compiler.{LinkedFrontend, Surface}
    route = ["sample", "pick"]

    sig = fn kind, domain, result ->
      %{
        "parameters" => [
          %{
            "name" => "x",
            "kind" => kind,
            "type" => "unknown",
            "default" => %{"status" => "missing"},
            "alternatives" => [domain]
          }
        ],
        "returns" => "unknown",
        "alternatives" => [result]
      }
    end

    plan = fn kind, other ->
      stub =
        for {domain, result} <- [{"int", "int"}, {other, "str"}] do
          %{"identity" => route, "overload" => true, "signatures" => [sig.(kind, domain, result)]}
        end

      observed = %{
        "root" => "sample",
        "failures" => [],
        "stub" => %{"symbols" => stub},
        "environment" => %{
          "modules" => [
            %{"identity" => ["sample"], "content_sha256" => String.duplicate("a", 64)}
          ]
        },
        "symbols" => [
          %{
            "identity" => route,
            "kind" => "call",
            "activity" => "sync",
            "signatures" => [sig.(kind, "int", "int")]
          }
        ]
      }

      library =
        LinkedFrontend.library(:python, "Reviewed.Sample", [observed], %{
          types: %{route => {["i64"], "i64"}}
        })

      {:ok, snapshot} = Surface.plan([library])
      [entry] = hd(snapshot.libraries).entries
      entry
    end

    assert %{reason: "ambiguous_stub_overload"} = plan.("keyword_only", "int")
    a = plan.("positional_only", "str").operation
    b = plan.("keyword_only", "str").operation
    assert a.operation_id == b.operation_id
    assert a.interface_id == b.interface_id
    refute a.binding_id == b.binding_id
  end

  test "unavailable unary signature requires accepted matching declaration" do
    row = ~w(retain builtins bytearray bytes handle)

    assert {:error, {:unreviewed_signature, "retain"}} =
             Static.python("Reviewed.Buffer", [row], %{
               "retain" => evidence(row, "unavailable", false)
             })

    assert {source, exports} =
             Static.python("Reviewed.Buffer", [row], %{
               "retain" => evidence(row, "unavailable", true)
             })

    assert is_binary(source) and is_binary(exports)
    mismatched = put_in(evidence(row)["callable"]["module"], "other")

    assert {:error, {:invalid_static_evidence, "retain"}} =
             Static.python("Reviewed.Buffer", [row], %{"retain" => mismatched})
  end

  test "static ownership combinations are closed and unsupported signatures typed" do
    row = ~w(both library both handle handle)

    assert {:error, {:unsupported_resource_policy, "both"}} =
             Static.python("Reviewed.Buffer", [row], %{"both" => evidence(row)})

    function = %{
      "args" => ["i64"],
      "result" => "Result<Vec<i64>,String>",
      "hidden" => false,
      "deprecated" => false,
      "source_sha256" => String.duplicate("a", 64)
    }

    assert {:error, {:invalid_rust_binding, "lib::call"}} =
             Static.rust("Reviewed.Rust", %{"lib::call" => function}, %{})

    supported = %{function | "result" => "Result<i64,String>"}
    assert {_, _, driver} = Static.rust("Reviewed.Rust", %{"lib::call" => supported}, %{})
    assert driver =~ "map_err(snakepit_guest::HandlerError::Foreign)"
    refute driver =~ "map_err(|_|"
  end

  test "the three reviewed ownership modes emit exact policy declarations" do
    rows = [
      ~w(copy library copy bytes bytes),
      ~w(retain library retain bytes handle),
      ~w(size library size handle i64)
    ]

    evidence = Map.new(rows, fn row -> {hd(row), evidence(row)} end)
    assert {source, table} = Static.python("Reviewed.Buffer", rows, evidence)
    assert source =~ ":handle"

    assert Enum.map(JSON.decode!(table), &{hd(&1["parameters"])["type"], &1["output"]}) ==
             [{"bytes", "bytes"}, {"bytes", "handle"}, {"handle", "i64"}]
  end

  test "source evidence uses qualified Rust identity and export collisions are rejected" do
    f = %{"args" => ["i64"], "result" => "i64", "hidden" => false, "deprecated" => false}

    functions = %{
      "alpha::echo" => Map.put(f, "source_sha256", String.duplicate("a", 64)),
      "beta::other" => Map.put(f, "source_sha256", String.duplicate("b", 64))
    }

    assert {_, table, _} = Static.rust("Reviewed.Rust", functions, %{})
    rows = JSON.decode!(table)

    assert Enum.find(rows, &(&1["library"] == "beta"))["source_sha256"] ==
             String.duplicate("b", 64)

    duplicate = Map.put(functions, "beta::echo", functions["beta::other"])
    assert {:error, {:duplicate_export, _}} = Static.rust("Reviewed.Rust", duplicate, %{})
  end

  test "text provenance rejects invalid UTF8 before semantic identity" do
    bad = put_in(observation("fixture", ["echo"])["provenance"]["source"], <<255>>)
    assert {:error, _} = normalize(bad)
  end
end
