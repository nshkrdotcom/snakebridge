defmodule SnakeBridge.ReviewContractTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Compiler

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

  test "overload resolution uses mypy/griffe static_analysis evidence, and placement changes the binding alone" do
    alias Compiler.{LinkedFrontend, Surface}
    route = ["sample", "pick"]

    live_sig = fn kind ->
      %{
        "parameters" => [
          %{
            "name" => "x",
            "kind" => kind,
            "type" => "unknown",
            "default" => %{"status" => "missing"}
          },
          %{
            "name" => "hidden",
            "kind" => "keyword_only",
            "type" => "unknown",
            "default" => %{"status" => "literal"}
          }
        ],
        "returns" => "unknown"
      }
    end

    plan = fn kind, static_analysis, keywords ->
      observed = %{
        "root" => "sample",
        "failures" => [],
        "static_analysis" => static_analysis,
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
            "signatures" => [live_sig.(kind)]
          }
        ]
      }

      library =
        LinkedFrontend.library(:python, "Reviewed.Sample", [observed], %{
          types: %{route => {["i64"], "i64"}},
          keywords: keywords
        })

      {:ok, snapshot} = Surface.plan([library])
      [entry] = hd(snapshot.libraries).entries
      entry
    end

    # 1. Unresolved multi-overload without mypy oracle -> blocked as ambiguous
    multi_griffe = %{
      "griffe" => %{
        "items" => %{
          "pick" => %{
            "overloads" => [
              %{"parameters" => [%{"name" => "x", "type_raw" => "int"}], "returns_raw" => "int"},
              %{"parameters" => [%{"name" => "x", "type_raw" => "str"}], "returns_raw" => "str"}
            ],
            "parameters" => [%{"name" => "x", "type_raw" => "int | str"}],
            "returns_raw" => "int | str"
          }
        }
      }
    }

    assert %{reason: "ambiguous_stub_overload"} = plan.("keyword_only", multi_griffe, %{})

    # 2. mypy catch-all overload fallback guardrail -> blocked explicitly
    catchall_mypy = %{
      "mypy_oracle" => %{
        "results" => %{
          "sample.pick" => %{
            "ok" => true,
            "revealed_normalized" => ["i64 | string"],
            "overload_policy" => "union_fallback",
            "warnings" => [%{"reason" => "catchall_overload_fallback"}]
          }
        }
      }
    }

    assert %{reason: "catchall_overload_fallback"} = plan.("keyword_only", catchall_mypy, %{})

    # 3. stubtest drift -> blocked explicitly
    drift = %{
      "stubtest" => %{
        "checked" => true,
        "drifts" => [%{"symbol" => "sample.pick", "detail" => "default mismatch"}]
      }
    }

    assert %{reason: "stub_runtime_drift"} = plan.("keyword_only", drift, %{})

    # 4. mypy rejected call -> conflicting_type_policy
    rejected_mypy = %{
      "mypy_oracle" => %{
        "results" => %{
          "sample.pick" => %{
            "ok" => false,
            "errors" => [%{"code" => "call-overload", "message" => "no matching overload"}]
          }
        }
      }
    }

    assert %{reason: "conflicting_type_policy"} = plan.("keyword_only", rejected_mypy, %{})

    # 5. mypy verified monomorphic projection: placement change updates binding_id alone
    verified_mypy = %{
      "mypy_oracle" => %{
        "results" => %{
          "sample.pick" => %{
            "ok" => true,
            "revealed_normalized" => ["i64"],
            "overload_policy" => "monomorphic",
            "warnings" => []
          }
        }
      }
    }

    a = plan.("positional_only", verified_mypy, %{}).operation
    b = plan.("keyword_only", verified_mypy, %{}).operation
    assert a.origin_status == "observed"
    assert a.operation_id == b.operation_id
    assert a.interface_id == b.interface_id
    refute a.binding_id == b.binding_id
  end

  test "observed ownership policy keeps source identity, fallibility and collisions visible" do
    alias Compiler.{Surface, LinkedFrontend}

    source = fn lib, name, result ->
      %{
        "namespace" => lib,
        "resolution" => %{},
        "source_sha256" => String.duplicate("a", 64),
        "items" => [
          %{
            "owner" => nil,
            "name" => name,
            "args" => ["Vec<u8>"],
            "generic" => false,
            "restricted" => false,
            "result" => result
          }
        ]
      }
    end

    lib = fn modules, policy ->
      LinkedFrontend.library(:rust, "Reviewed.Buffer", modules, policy)
    end

    a = source.("alpha", "copy", "Vec<u8>")
    b = source.("beta", "size", "Result<i64,String>")

    spec =
      lib.([a, b], %{"alpha::copy" => :retain, "beta::size" => :borrow})

    changed =
      update_in(a["items"], fn [item] ->
        [Map.merge(item, %{"declared_in" => ["inner"], "declared_name" => "source"})]
      end)

    binding = fn source ->
      {:ok, plan} = Surface.plan([lib.([source], %{})])
      [entry] = hd(plan.libraries).entries
      entry.operation
    end

    original = binding.(a)
    moved = binding.(changed)
    assert original.operation_id == moved.operation_id
    assert original.interface_id == moved.interface_id
    refute original.binding_id == moved.binding_id

    assert {:ok, [%{guest: [table, driver]}]} = Surface.generate([spec])

    assert Enum.map(JSON.decode!(table.source), &{hd(&1["parameters"])["type"], &1["output"]}) ==
             [{"bytes", %{"handle" => "buffer"}}, {%{"handle" => "buffer"}, "i64"}]

    assert driver.source =~ "snakepit_guest::HandlerError::Foreign"

    assert {:error, {:review_required, ["name_collision"]}} =
             Surface.generate([lib.([a, source.("beta", "copy", "Vec<u8>")], %{})])

    assert {:error, {:review_required, _}} =
             Surface.generate([lib.([b], %{"beta::size" => :retain})])
  end

  test "text provenance rejects invalid UTF8 before semantic identity" do
    bad = put_in(observation("fixture", ["echo"])["provenance"]["source"], <<255>>)
    assert {:error, _} = normalize(bad)
  end
end
