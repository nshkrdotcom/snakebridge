defmodule SnakeBridge.StructuralFFITest do
  use ExUnit.Case, async: true

  alias SnakeBridge.Compiler.{LinkedFrontend, RustType, Static, Surface}

  test "Pattern 1: canonical crate/path/generic resource matching rejects collisions and bare Value" do
    resources = %{
      "Widget" => %{"kind" => "widget", "rust_type" => "chosen::Widget<String>"},
      "GzEncoder" => %{"kind" => "gz_encoder", "rust_type" => "flate2::write::GzEncoder<Vec<u8>>"}
    }

    # Exact canonical match succeeds
    chosen_ast =
      RustType.from_observer(%{
        "kind" => "borrowed_ref",
        "mutable" => false,
        "lifetime" => nil,
        "inner" => %{
          "kind" => "resolved_path",
          "crate" => "chosen",
          "path" => ["chosen", "Widget"],
          "short" => "Widget",
          "args" => [
            %{
              "kind" => "resolved_path",
              "crate" => "alloc",
              "path" => ["alloc", "string", "String"],
              "short" => "String",
              "args" => []
            }
          ]
        }
      })

    assert {:ok, %{"handle" => "widget"}, {:handle, "widget", :borrow, false}, :borrow} =
             RustType.lower_input(chosen_ast, resources)

    # Cross-crate short-name collision is REJECTED
    other_crate_ast =
      RustType.from_observer(%{
        "kind" => "borrowed_ref",
        "mutable" => false,
        "lifetime" => nil,
        "inner" => %{
          "kind" => "resolved_path",
          "crate" => "other",
          "path" => ["other", "Widget"],
          "short" => "Widget",
          "args" => [
            %{
              "kind" => "resolved_path",
              "crate" => "alloc",
              "path" => ["alloc", "string", "String"],
              "short" => "String",
              "args" => []
            }
          ]
        }
      })

    assert :error == RustType.lower_input(other_crate_ast, resources)

    # Same-crate generic argument mismatch is REJECTED (&chosen::Widget<u8> != chosen::Widget<String>)
    wrong_arg_ast =
      RustType.from_observer(%{
        "kind" => "borrowed_ref",
        "mutable" => false,
        "lifetime" => nil,
        "inner" => %{
          "kind" => "resolved_path",
          "crate" => "chosen",
          "path" => ["chosen", "Widget"],
          "short" => "Widget",
          "args" => [%{"kind" => "primitive", "name" => "u8"}]
        }
      })

    assert :error == RustType.lower_input(wrong_arg_ast, resources)

    # Sibling-module re-export disambiguation: flate2::gz::write::GzEncoder matches,
    # flate2::gz::read::GzEncoder is REJECTED
    write_gz =
      RustType.from_observer(%{
        "kind" => "resolved_path",
        "crate" => "flate2",
        "path" => ["flate2", "gz", "write", "GzEncoder"],
        "short" => "GzEncoder",
        "args" => [
          %{
            "kind" => "resolved_path",
            "crate" => "alloc",
            "path" => ["alloc", "vec", "Vec"],
            "short" => "Vec",
            "args" => [%{"kind" => "primitive", "name" => "u8"}]
          }
        ]
      })

    read_gz =
      RustType.from_observer(%{
        "kind" => "resolved_path",
        "crate" => "flate2",
        "path" => ["flate2", "gz", "read", "GzEncoder"],
        "short" => "GzEncoder",
        "args" => [
          %{
            "kind" => "resolved_path",
            "crate" => "alloc",
            "path" => ["alloc", "vec", "Vec"],
            "short" => "Vec",
            "args" => [%{"kind" => "primitive", "name" => "u8"}]
          }
        ]
      })

    assert :error = RustType.lower_output(write_gz, resources)
    refute RustType.lookup_owner_resource("Widget", nil, resources)
    assert {:ok, bare} = RustType.parse("Widget<String>")
    assert :error = RustType.lookup_resource(bare, resources)

    refute RustType.lookup_owner_resource("Widget", ["chosen", "inner", "Widget"], resources)

    refute RustType.lookup_owner_resource("Widget", ["other", "Widget"], %{
             "other::Widget" => resources["Widget"]
           })

    assert :error = RustType.lower_input("serde_json::foreign::Value", %{})

    resources =
      RustType.bind_resources(resources, [
        %{
          "namespace" => "flate2::write",
          "items" => [
            %{
              "owner_name" => "GzEncoder",
              "owner_canon" => ["flate2", "gz", "write", "GzEncoder"]
            }
          ]
        }
      ])

    assert {:ok, %{"handle" => "gz_encoder"}, _, _} = RustType.lower_output(write_gz, resources)
    assert :error == RustType.lower_output(read_gz, resources)

    # Bare "Value" and local crate::Value are REJECTED as json; serde_json::Value is accepted
    assert :error == RustType.lower_input("Value", %{})
    assert :error == RustType.lower_input("mycrate::Value", %{})
    assert {:ok, "json", :json_owned, nil} = RustType.lower_input("serde_json::Value", %{})
    assert {:ok, "json", :json_ref, nil} = RustType.lower_input("&serde_json::Value", %{})

    serde_ast =
      RustType.from_observer(%{
        "kind" => "resolved_path",
        "crate" => "serde_json",
        "path" => ["serde_json", "value", "Value"],
        "short" => "Value",
        "args" => []
      })

    assert {:ok, "json", :copy, _} = RustType.lower_output(serde_ast, %{})
  end

  test "Pattern 1: structural generic substitution handles nested commas and Result<Option<Vec<T>>, E>" do
    owner_res = %{"kind" => "box", "rust_type" => "demo::Boxed<HashMap<String, Vec<u8>>, i32>"}
    owner_args = RustType.owner_type_args(owner_res)
    assert length(owner_args) == 2
    assert RustType.format(Enum.at(owner_args, 0)) == "HashMap<String, Vec<u8>>"
    assert RustType.format(Enum.at(owner_args, 1)) == "i32"

    {:ok, res_ast} = RustType.parse("Result<Option<Vec<T>>, Error>")
    {:ok, i32_ast} = RustType.parse("i32")

    substituted =
      RustType.substitute(res_ast, %{
        owner_ast: nil,
        owner_type_args: [],
        method_type_args: [i32_ast],
        named_generics: %{"T" => {:method, i32_ast}},
        borrow_method_arg: false
      })

    assert RustType.format(substituted) == "Result<Option<Vec<i32>>, Error>"

    assert {:ok, %{"option" => %{"list" => "i32"}}, {:option, {:vec, :copy}}, %{fallible: true}} =
             RustType.lower_output(substituted, %{})
  end

  test "Pattern 2: single recursive compositional Rust codec lowers and emits arbitrary nesting" do
    # Nested inputs: Option<Vec<i32>>, BTreeMap<String, Vec<Option<i32>>>, &[u16], (String, Vec<u8>, isize, usize)
    assert {:ok, inputs, output, out_info} =
             Static.direct_types(
               [
                 "Option<Vec<i32>>",
                 "BTreeMap<String, Vec<Option<i32>>>",
                 "&[u16]",
                 "(String, Vec<u8>, isize, usize)"
               ],
               "Result<HashMap<String, (Vec<Option<bool>>, usize)>, Error>"
             )

    assert inputs == [
             {%{"option" => %{"list" => "i32"}}, nil},
             {%{"map" => %{"list" => %{"option" => "i32"}}}, nil},
             {%{"list" => "u16"}, nil},
             {%{"tuple" => ["string", "bytes", "i64", "u64"]}, nil}
           ]

    assert output == %{
             "map" => %{"tuple" => [%{"list" => %{"option" => "boolean"}}, "u64"]}
           }

    assert out_info.fallible == true

    # Emit recursive Rust decode and encode expressions directly from the codec plans
    [c0, c1, c2, c3] = out_info.arg_codecs
    {decl0, arg0} = RustType.emit_decode(c0, 0)
    assert decl0 =~ "read_option_with"
    assert decl0 =~ "read_list_with"
    assert arg0 == "a0"

    {decl1, _} = RustType.emit_decode(c1, 1)
    assert decl1 =~ "read_map_with"
    assert decl1 =~ "read_list_with"
    assert decl1 =~ "read_option_with"

    {decl2, arg2} = RustType.emit_decode(c2, 2)
    assert decl2 =~ "read_list_with"
    assert arg2 == "a2.as_slice()"

    {decl3, _} = RustType.emit_decode(c3, 3)
    assert decl3 =~ "read_tuple_items"
    assert decl3 =~ "<isize>::read"
    assert decl3 =~ "<usize>::read"

    enc = RustType.emit_encode(out_info.result_codec, "out")
    assert enc =~ "write_map_with"
    assert enc =~ "write_tuple"
    assert enc =~ "write_list_with"
    assert enc =~ "write_option_with"

    # WIT return-position borrow ban: only &'static str is permitted
    assert {:ok, "string", :static_str, %{static_str: true}} =
             RustType.lower_output("&'static str")

    assert :error == RustType.lower_output("&str")
    assert :error == RustType.lower_output("&'a str")
    assert :error == RustType.lower_output("&[u8]")
    assert :error == RustType.lower_output("Option<&str>")
    assert :error == RustType.lower_output("Vec<&str>")

    # Ambiguous nested Option<Option<T>> is rejected
    assert :error == RustType.lower_input("Option<Option<i32>>")
    assert {:ok, _, borrowed, nil} = RustType.lower_input("&Vec<i64>")
    assert {binding, "&a0"} = RustType.emit_decode(borrowed, 0)
    assert binding =~ "let a0 ="
    assert :error = RustType.lower_input("&mut Vec<i64>")
    assert :error == RustType.lower_output("Option<Option<i32>>")
  end

  test "Pattern 3: Python dynamic-by-default infers concrete annotations, falls back to dynamic, and preserves hard fences" do
    sha = String.duplicate("b", 64)

    observed = %{
      "root" => "demo",
      "failures" => [],
      "environment" => %{
        "modules" => [%{"identity" => ["demo"], "content_sha256" => sha}]
      },
      "static_analysis" => %{
        "griffe" => %{
          "items" => %{
            "untyped" => %{
              "parameters" => [%{"name" => "x", "type_raw" => "unknown"}],
              "returns_raw" => "unknown"
            },
            "typed_nested" => %{
              "parameters" => [
                %{"name" => "xs", "type_raw" => "list[int]"},
                %{"name" => "cfg", "type_raw" => "dict[str, str]"}
              ],
              "returns_raw" => "tuple[int, str]"
            },
            "with_callback" => %{
              "parameters" => [%{"name" => "cb", "type_raw" => "Callable[[int], int]"}],
              "returns_raw" => "int"
            },
            "Box.size" => %{
              "kind" => "attr",
              "returns_raw" => "tuple[int, int]"
            },
            "Box.meta" => %{
              "kind" => "attr",
              "returns_raw" => "Any"
            }
          }
        }
      },
      "symbols" => [
        %{
          "identity" => ["demo", "untyped"],
          "kind" => "call",
          "activity" => "sync",
          "signatures" => [
            %{
              "parameters" => [
                %{
                  "name" => "x",
                  "kind" => "positional_or_keyword",
                  "type" => "unknown",
                  "default" => %{"status" => "missing"}
                }
              ],
              "returns" => "unknown"
            }
          ]
        },
        %{
          "identity" => ["demo", "typed_nested"],
          "kind" => "call",
          "activity" => "sync",
          "signatures" => [
            %{
              "parameters" => [
                %{
                  "name" => "xs",
                  "kind" => "positional_or_keyword",
                  "type" => "unknown",
                  "default" => %{"status" => "missing"}
                },
                %{
                  "name" => "cfg",
                  "kind" => "positional_or_keyword",
                  "type" => "unknown",
                  "default" => %{"status" => "missing"}
                }
              ],
              "returns" => "unknown"
            }
          ]
        },
        %{
          "identity" => ["demo", "with_callback"],
          "kind" => "call",
          "activity" => "sync",
          "signatures" => [
            %{
              "parameters" => [
                %{
                  "name" => "cb",
                  "kind" => "positional_or_keyword",
                  "type" => "unknown",
                  "default" => %{"status" => "missing"}
                }
              ],
              "returns" => "unknown"
            }
          ]
        }
      ]
    }

    lib =
      LinkedFrontend.library(:python, "Demo.Dynamic", [observed], %{
        resources: %{"demo.Box" => %{"kind" => "box"}}
      })

    {:ok, plan} = Surface.plan([lib], :full)
    entries = hd(plan.libraries).entries
    by_route = Map.new(entries, &{&1.route, &1})

    # Untyped function succeeds with dynamic-by-default (zero manual types!)
    assert by_route[["demo", "untyped"]].status == "selected"
    # Annotated nested containers tighten to exact closed wire types
    assert by_route[["demo", "typed_nested"]].status == "selected"
    # Griffe attributes on declared resources auto-discover without policy[:types]
    assert by_route[["demo", "Box", "size"]].status == "selected"
    assert by_route[["demo", "Box", "meta"]].status == "selected"
    # Callable parameter is REFUSED (never silently turned into dynamic)
    assert by_route[["demo", "with_callback"]].status == "unsupported"
    assert by_route[["demo", "with_callback"]].reason == "unsupported_or_missing_type"

    {:ok, [%{guest: [exports_file]}]} = Surface.emit(plan)
    by_name = exports_file.source |> JSON.decode!() |> Map.new(&{&1["name"], &1})

    assert Enum.map(by_name["untyped"]["parameters"], &Map.take(&1, ~w(name required type))) == [
             %{"name" => "x", "required" => true, "type" => "dynamic"}
           ]

    for row <- Map.values(by_name), parameter <- row["parameters"] do
      assert Enum.sort(Map.keys(parameter)) == ~w(kind mode name nullable passing required type)
      assert parameter["passing"] in ["positional", "keyword", "receiver"]
    end

    assert by_name["untyped"]["output"] == "dynamic"

    assert Enum.map(by_name["typed_nested"]["parameters"], &Map.take(&1, ~w(name required type))) ==
             [
               %{"name" => "xs", "required" => true, "type" => %{"list" => "i64"}},
               %{"name" => "cfg", "required" => true, "type" => %{"map" => "string"}}
             ]

    assert by_name["typed_nested"]["output"] == %{"tuple" => ["i64", "string"]}
    assert by_name["box_size"]["output"] == %{"tuple" => ["i64", "i64"]}
    assert by_name["box_meta"]["output"] == "dynamic"
  end
end
