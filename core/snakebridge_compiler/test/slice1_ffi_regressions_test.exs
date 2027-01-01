defmodule SnakeBridge.Slice1FFIRegressionsTest do
  use ExUnit.Case, async: true

  alias SnakeBridge.Compiler.{LinkedFrontend, Surface}

  @digest String.duplicate("a", 64)

  test "class and static methods bind their observed signature without requiring an instance resource" do
    symbols =
      for kind <- ~w(class_method static_method) do
        %{
          "identity" => ["status_codes", "Codes", kind],
          "kind" => kind,
          "activity" => "sync",
          "origin" => ["status_codes"],
          "doc" => "bound code predicate",
          "signatures" => [
            %{
              "parameters" => [
                %{
                  "name" => "value",
                  "kind" => "positional_or_keyword",
                  "type" => "int",
                  "default" => %{"status" => "missing"}
                }
              ],
              "returns" => "bool"
            }
          ]
        }
      end

    spec = LinkedFrontend.library(:python, "BoundCodes", [py_obs("status_codes", symbols)], %{})
    {:ok, plan} = Surface.plan([Map.put(spec, :preferred, Enum.map(symbols, & &1["identity"]))])
    [report] = Surface.review(plan).libraries
    assert report.blockers == []
    {:ok, [build]} = Surface.emit(plan, plan.id)
    [exports] = build.guest
    rows = JSON.decode!(exports.source)
    assert Enum.sort(Enum.map(rows, & &1["call_kind"])) == ~w(class_method static_method)

    for row <- rows do
      assert Enum.map(row["parameters"], & &1["name"]) == ["value"]
      assert hd(row["parameters"])["passing"] == "keyword"
      refute Map.has_key?(row, "receiver_type")
    end
  end

  defp py_obs(lib, symbols) do
    %{
      "root" => lib,
      "failures" => [],
      "environment" => %{
        "python" => %{"version" => "3.13.15"},
        "modules" => [%{"identity" => [lib], "content_sha256" => @digest}]
      },
      "symbols" => symbols
    }
  end

  defp py_param(name, kind, default_status \\ "missing", default_value \\ nil) do
    %{
      "name" => name,
      "kind" => kind,
      "type" => "unknown",
      "default" =>
        if(default_status == "literal",
          do: %{"status" => "literal", "value" => default_value},
          else: %{"status" => default_status}
        )
    }
  end

  test "Fix 1: Python variadic *args/**kwargs refused fail-closed unless explicitly opted in" do
    obs =
      py_obs("demo", [
        %{
          "identity" => ["demo", "wrap"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["demo"],
          "doc" => "wrap with kwargs",
          "signatures" => [
            %{
              "parameters" => [
                py_param("text", "positional_or_keyword"),
                py_param("kwargs", "var_keyword")
              ],
              "returns" => "unknown"
            }
          ]
        },
        %{
          "identity" => ["demo", "gcd"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["demo"],
          "doc" => "variadic only",
          "signatures" => [
            %{
              "parameters" => [py_param("integers", "var_positional")],
              "returns" => "unknown"
            }
          ]
        }
      ])

    # Default policy refuses both variadics fail-closed
    spec_default = LinkedFrontend.library(:python, "DemoMod", [obs], %{})

    {:ok, plan_default} =
      Surface.plan([Map.put(spec_default, :preferred, [["demo", "wrap"]])], :preferred)

    [rep_default] = Surface.review(plan_default).libraries
    wrap_entry = Enum.find(rep_default.entries, &(&1.route == ["demo", "wrap"]))
    assert wrap_entry.status != "selected"
    assert wrap_entry.reason == "unsupported_variadic_parameters"

    # Explicit ignore_variadic accepts fixed-arity projection of wrap(text, **kwargs)
    spec_optin =
      LinkedFrontend.library(:python, "DemoMod", [obs], %{ignore_variadic: [["demo", "wrap"]]})

    {:ok, plan_optin} =
      Surface.plan([Map.put(spec_optin, :preferred, [["demo", "wrap"]])], :preferred)

    [rep_optin] = Surface.review(plan_optin).libraries
    assert rep_optin.blockers == []

    assert Enum.any?(
             rep_optin.entries,
             &(&1.route == ["demo", "wrap"] and &1.status == "selected")
           )

    # Variadic-only function gcd(*integers) stays refused even if listed in ignore_variadic
    spec_gcd =
      LinkedFrontend.library(:python, "DemoMod", [obs], %{ignore_variadic: [["demo", "gcd"]]})

    {:ok, plan_gcd} = Surface.plan([Map.put(spec_gcd, :preferred, [["demo", "gcd"]])], :preferred)
    [rep_gcd] = Surface.review(plan_gcd).libraries
    gcd_entry = Enum.find(rep_gcd.entries, &(&1.route == ["demo", "gcd"]))
    assert gcd_entry.status != "selected"
    assert gcd_entry.reason == "unsupported_variadic_parameters"
  end

  test "Fix 2: Python optional positional parameters emit multi-arity Elixir wrappers" do
    obs =
      py_obs("codecs_demo", [
        %{
          "identity" => ["codecs_demo", "encode"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["codecs_demo"],
          "doc" => "encode text",
          "signatures" => [
            %{
              "parameters" => [
                py_param("obj", "positional_or_keyword"),
                py_param("encoding", "positional_or_keyword", "literal", "utf-8"),
                py_param("errors", "positional_or_keyword", "literal", "strict")
              ],
              "returns" => "unknown"
            }
          ]
        },
        %{
          "identity" => ["codecs_demo", "blake2b"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["codecs_demo"],
          "doc" => "hash with positional default and kw-only option",
          "signatures" => [
            %{
              "parameters" => [
                py_param("data", "positional_or_keyword", "present_unknown"),
                py_param("digest_size", "keyword_only", "literal", 64)
              ],
              "returns" => "unknown"
            }
          ]
        }
      ])

    policy = %{
      keywords: %{
        ["codecs_demo", "blake2b"] => %{"digest_size" => %{"type" => "i64"}}
      }
    }

    spec =
      LinkedFrontend.library(:python, "CodecsDemo", [obs], policy)
      |> Map.put(:preferred, [["codecs_demo", "encode"], ["codecs_demo", "blake2b"]])

    {:ok, plan} = Surface.plan([spec], :preferred)
    assert hd(Surface.review(plan).libraries).blockers == []
    {:ok, [build]} = Surface.emit(plan)
    [wrapper] = build.elixir
    [exports_artifact] = build.guest

    # encode(ctx, obj), encode(ctx, obj, encoding), encode(ctx, obj, encoding, errors) -> arities 2, 3, 4
    assert {"encode", 2} in wrapper.exports
    assert {"encode", 3} in wrapper.exports
    assert {"encode", 4} in wrapper.exports

    # blake2b(ctx), blake2b(ctx, data_or_opts), blake2b(ctx, data, opts) -> arities 1, 2, 3
    assert {"blake2b", 1} in wrapper.exports
    assert {"blake2b", 2} in wrapper.exports
    assert {"blake2b", 3} in wrapper.exports
    assert wrapper.source =~ "{:options, options}"

    # Generated Elixir parses cleanly and exports satisfy runtime schema
    assert {:ok, _ast} = Code.string_to_quoted(wrapper.source)
    entries = JSON.decode!(exports_artifact.source)
    assert length(entries) == 2

    for row <- entries do
      refute Map.has_key?(row, "keywords")

      assert Enum.all?(
               row["parameters"],
               &(Map.has_key?(&1, "kind") and
                   &1["passing"] in ["positional", "keyword", "receiver"])
             )

      assert Enum.all?(row["parameters"], fn parameter ->
               Enum.all?(~w(name type required nullable mode kind passing), fn key ->
                 Map.has_key?(parameter, key)
               end)
             end)
    end
  end

  test "Fix 3: invalid keyword type policy rejected at compile time" do
    obs =
      py_obs("kw_demo", [
        %{
          "identity" => ["kw_demo", "fmt"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["kw_demo"],
          "doc" => "format",
          "signatures" => [
            %{
              "parameters" => [
                py_param("data", "positional_or_keyword"),
                py_param("newline", "keyword_only", "literal", true)
              ],
              "returns" => "unknown"
            }
          ]
        }
      ])

    # Invalid alias "bool" (runtime expects "boolean") must fail at plan time
    assert_raise ArgumentError, ~r/invalid keyword type/, fn ->
      spec_bad =
        LinkedFrontend.library(:python, "KwDemo", [obs], %{
          keywords: %{["kw_demo", "fmt"] => %{"newline" => %{"type" => "bool"}}}
        })
        |> Map.put(:preferred, [["kw_demo", "fmt"]])

      Surface.plan([spec_bad], :preferred)
    end

    # Nested invalid container type must also fail at plan time
    assert_raise ArgumentError, ~r/invalid keyword type/, fn ->
      spec_nested =
        LinkedFrontend.library(:python, "KwDemo", [obs], %{
          keywords: %{["kw_demo", "fmt"] => %{"newline" => %{"type" => %{"list" => "bool"}}}}
        })
        |> Map.put(:preferred, [["kw_demo", "fmt"]])

      Surface.plan([spec_nested], :preferred)
    end

    for rule <- [
          %{"type" => "u8", "min" => 0},
          %{"type" => "u8", "min" => 0, "max" => 256},
          %{"type" => %{"tuple" => List.duplicate("string", 33)}},
          %{"type" => %{"record" => [%{"name" => "x", "type" => "string"}]}},
          %{"type" => %{"enum" => %{"repr" => "string", "values" => ["a", "a"]}}},
          %{"type" => %{"flags" => -1}}
        ] do
      assert_raise ArgumentError, fn ->
        LinkedFrontend.library(:python, "KwDemo", [obs], %{
          keywords: %{["kw_demo", "fmt"] => %{"newline" => rule}}
        })
        |> Map.put(:preferred, [["kw_demo", "fmt"]])
        |> then(&Surface.plan([&1], :preferred))
      end
    end

    # Valid "boolean" succeeds
    spec =
      LinkedFrontend.library(:python, "KwDemo", [obs], %{
        keywords: %{["kw_demo", "fmt"] => %{"newline" => %{"type" => "boolean"}}}
      })
      |> Map.put(:preferred, [["kw_demo", "fmt"]])

    {:ok, plan} = Surface.plan([spec], :preferred)
    assert hd(Surface.review(plan).libraries).blockers == []
  end

  test "Fix 4 & Fix 5: Rust non-Display Result errors use ErrorFmt and method monomorphize preserves receiver" do
    obs = [
      %{
        "namespace" => "camino_demo",
        "source_sha256" => @digest,
        "resolution" => %{"crate" => "camino_demo", "version" => "1.0.0"},
        "items" => [
          %{
            "symbol" => "Utf8PathBuf::push",
            "name" => "push",
            "owner_name" => "Utf8PathBuf",
            "owner_canon" => ["camino_demo", "Utf8PathBuf"],
            "receiver" => %{"kind" => "borrow_mut"},
            "generic" => true,
            "generics" => ["P"],
            "args" => ["self", "P"],
            "arg_types_ast" => [
              %{"kind" => "self", "mode" => "borrow_mut"},
              %{"kind" => "generic", "name" => "P"}
            ],
            "result" => "Result<(), OpaqueErr>",
            "result_ast" => %{
              "kind" => "resolved_path",
              "crate" => "core",
              "path" => ["core", "result", "Result"],
              "short" => "Result",
              "args" => [
                %{"kind" => "tuple", "elems" => []},
                %{
                  "kind" => "resolved_path",
                  "crate" => "camino_demo",
                  "path" => ["camino_demo", "OpaqueErr"],
                  "short" => "OpaqueErr",
                  "args" => []
                }
              ]
            },
            "doc" => "push path segment"
          }
        ]
      }
    ]

    policy = %{
      resources: %{
        "Utf8PathBuf" => %{"kind" => "utf8_path_buf", "rust_type" => "camino_demo::Utf8PathBuf"}
      },
      monomorphize: %{
        "camino_demo::Utf8PathBuf::push" => %{"arg_types" => ["&str"]}
      }
    }

    spec =
      LinkedFrontend.library(:rust, "CaminoDemo", obs, policy)
      |> Map.put(:preferred, ["camino_demo::Utf8PathBuf::push"])

    {:ok, plan} = Surface.plan([spec], :preferred)
    assert hd(Surface.review(plan).libraries).blockers == []
    {:ok, [build]} = Surface.emit(plan)
    [_exports, main_rs] = build.guest

    for types <- [[], ["&str", "&str"]] do
      bad = put_in(policy, [:monomorphize, "camino_demo::Utf8PathBuf::push", "arg_types"], types)

      invalid =
        LinkedFrontend.library(:rust, "CaminoDemo", obs, bad)
        |> Map.put(:preferred, ["camino_demo::Utf8PathBuf::push"])

      {:ok, rejected} = Surface.plan([invalid], :preferred)
      assert hd(Surface.review(rejected).libraries).blockers != []
    end

    # Fix 5: receiver a0 is preserved and &str is a1 -> (a0).push(a1)
    assert main_rs.source =~ "(a0).push(a1)"
    refute main_rs.source =~ "(a0).push()"

    # Fix 4: fallible Result uses ErrorFmt autoref helper instead of raw e.to_string()
    assert main_rs.source =~ "ErrorFmt(&e)).format_err()"
    refute main_rs.source =~ "e.to_string()"
  end
end
