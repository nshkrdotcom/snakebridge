defmodule SnakeBridge.Compiler.Slice4DiscoveryQualityTest do
  use ExUnit.Case, async: true

  alias SnakeBridge.Compiler.{LinkedFrontend, RustType, Surface}

  @sha String.duplicate("a", 64)

  test "S4.1: Option<&[u8]> and Option<&str> emit function-item read_option_with without closure lifetime traps" do
    assert {:ok, %{"option" => "bytes"}, {:option, :byte_slice}, nil} =
             RustType.lower_input("Option<&[u8]>")

    assert {:ok, %{"option" => "string"}, {:option, :str_ref}, nil} =
             RustType.lower_input("Option<&str>")

    {bytes_decl, bytes_expr} = RustType.emit_decode({:option, :byte_slice}, 1)

    assert bytes_decl =~
             "read_option_with(args[1], b, input_budget, snakebridge_guest::linked::byte_slice)"

    refute bytes_decl =~ "|v"
    assert bytes_expr == "a1"

    {str_decl, str_expr} = RustType.emit_decode({:option, :str_ref}, 2)

    assert str_decl =~
             "read_option_with(args[2], b, input_budget, snakebridge_guest::linked::text_with)"

    refute str_decl =~ "|v"
    assert str_expr == "a2"
  end

  test "S4.1: const-generic owners parse, bind resources, substitute CAP, and emit turbofish" do
    assert {:ok, {:path, "arrayvec", ["arrayvec", "ArrayString"], [{:const, "16"}]}} =
             RustType.parse("arrayvec::ArrayString<16>")

    assert RustType.format({:path, "arrayvec", ["arrayvec", "ArrayString"], [{:const, "16"}]}) ==
             "arrayvec::ArrayString<16>"

    observed = %{
      "namespace" => "arrayvec",
      "source_sha256" => @sha,
      "resolution" => %{"crate" => "arrayvec", "version" => "0.7.9"},
      "sources" => %{"lib.rs" => @sha},
      "module_conditions" => %{},
      "unprojected_imports" => [],
      "items" => [
        %{
          "owner" => true,
          "owner_name" => "ArrayString",
          "owner_canon" => ["arrayvec", "array_string", "ArrayString"],
          "owner_generics" => ["CAP"],
          "parameterized_owner" => true,
          "name" => "from",
          "args" => ["&str"],
          "arg_types_ast" => [
            %{
              "kind" => "borrowed_ref",
              "mutable" => false,
              "lifetime" => nil,
              "inner" => %{"kind" => "primitive", "name" => "str"}
            }
          ],
          "result" => "Result<ArrayString<CAP>,CapacityError>",
          "result_ast" => %{
            "kind" => "resolved_path",
            "crate" => "core",
            "path" => ["core", "result", "Result"],
            "short" => "Result",
            "args" => [
              %{
                "kind" => "resolved_path",
                "crate" => "arrayvec",
                "path" => ["arrayvec", "array_string", "ArrayString"],
                "short" => "ArrayString",
                "args" => [
                  %{
                    "kind" => "generic",
                    "name" => "CAP",
                    "binder" => "owner",
                    "index" => 0,
                    "is_const" => true
                  }
                ]
              },
              %{
                "kind" => "resolved_path",
                "crate" => "arrayvec",
                "path" => ["arrayvec", "errors", "CapacityError"],
                "short" => "CapacityError",
                "args" => []
              }
            ]
          },
          "generic" => false,
          "generics" => [],
          "receiver" => nil,
          "restricted" => false,
          "deprecated" => false,
          "conditions" => [],
          "eligibility" => "needs_handle",
          "loss_reasons" => [],
          "doc" => "Construct bounded ArrayString"
        },
        %{
          "owner" => true,
          "owner_name" => "ArrayString",
          "owner_canon" => ["arrayvec", "array_string", "ArrayString"],
          "owner_generics" => ["CAP"],
          "parameterized_owner" => true,
          "name" => "len",
          "args" => ["self"],
          "arg_types_ast" => [%{"kind" => "self", "mode" => "borrow"}],
          "result" => "usize",
          "result_ast" => %{"kind" => "primitive", "name" => "usize"},
          "generic" => false,
          "generics" => [],
          "receiver" => %{"kind" => "borrow"},
          "restricted" => false,
          "deprecated" => false,
          "conditions" => [],
          "eligibility" => "needs_handle",
          "loss_reasons" => [],
          "doc" => "Return byte length"
        }
      ]
    }

    policy = %{
      resources: %{
        "array_string_16" => %{
          "kind" => "array_string_16",
          "rust_type" => "arrayvec::ArrayString<16>"
        }
      }
    }

    lib =
      LinkedFrontend.library(:rust, "Slice4.ArrayVec", [observed], policy)
      |> Map.put(:preferred, ["arrayvec::ArrayString::from", "arrayvec::ArrayString::len"])

    assert {:ok, [build]} = Surface.generate([lib], :preferred)
    main_rs = Enum.find(build.guest, &String.ends_with?(&1.path, "main.rs")).source
    assert main_rs =~ "arrayvec::ArrayString::<16>::from("
    assert main_rs =~ "ArrayString16(arrayvec::ArrayString<16>)"
  end

  test "S4.1: deprecated Rust items fail closed by default and succeed only with explicit opt-in" do
    observed = %{
      "namespace" => "base64",
      "source_sha256" => @sha,
      "resolution" => %{"crate" => "base64", "version" => "0.22.1"},
      "sources" => %{"lib.rs" => @sha},
      "module_conditions" => %{},
      "unprojected_imports" => [],
      "items" => [
        %{
          "owner" => nil,
          "owner_name" => nil,
          "owner_canon" => nil,
          "owner_generics" => [],
          "parameterized_owner" => false,
          "name" => "encode",
          "args" => ["&[u8]"],
          "arg_types_ast" => [
            %{
              "kind" => "borrowed_ref",
              "mutable" => false,
              "lifetime" => nil,
              "inner" => %{"kind" => "slice", "inner" => %{"kind" => "primitive", "name" => "u8"}}
            }
          ],
          "result" => "String",
          "result_ast" => %{
            "kind" => "resolved_path",
            "crate" => "alloc",
            "path" => ["alloc", "string", "String"],
            "short" => "String",
            "args" => []
          },
          "generic" => false,
          "generics" => [],
          "receiver" => nil,
          "restricted" => false,
          "deprecated" => true,
          "conditions" => [],
          "eligibility" => "needs_declaration",
          "loss_reasons" => [%{"reason" => "deprecated", "detail" => "deprecated upstream item"}],
          "doc" => "Deprecated encode"
        }
      ]
    }

    # Default: refused fail-closed with distinct reason `deprecated_declaration`
    lib_default = LinkedFrontend.library(:rust, "Slice4.Base64Default", [observed], %{})
    {:ok, snap_default} = Surface.plan([lib_default])

    assert [%{reason: "deprecated_declaration", status: "unsupported"}] =
             hd(snap_default.libraries).entries

    # Explicit opt-in: succeeds and emits `#![allow(deprecated, ...)]`
    lib_opt_in =
      LinkedFrontend.library(:rust, "Slice4.Base64OptIn", [observed], %{
        allow_deprecated: ["base64::encode"]
      })
      |> Map.put(:preferred, ["base64::encode"])

    assert {:ok, [build]} = Surface.generate([lib_opt_in], :preferred)
    main_rs = Enum.find(build.guest, &String.ends_with?(&1.path, "main.rs")).source
    assert main_rs =~ "#![allow(deprecated,"
    assert main_rs =~ "base64::encode("
  end

  test "S4.2: Python overloads require mypy monomorphic proof, handle returns bind receiver_type, and negative reasons stay specific" do
    observed = %{
      "root" => "sample_et",
      "failures" => [],
      "environment" => %{
        "modules" => [%{"identity" => ["sample_et"], "content_sha256" => @sha, "origin" => "py"}]
      },
      "static_analysis" => %{
        "griffe" => %{
          "items" => %{
            "parse_xml" => %{
              "overloads" => [
                %{
                  "parameters" => [%{"name" => "src", "type_raw" => "str"}],
                  "returns_raw" => "Element"
                },
                %{
                  "parameters" => [%{"name" => "src", "type_raw" => "bytes"}],
                  "returns_raw" => "Element"
                }
              ],
              "parameters" => [%{"name" => "src", "type_raw" => "str | bytes"}],
              "returns_raw" => "Element"
            },
            "unverified_ov" => %{
              "overloads" => [
                %{
                  "parameters" => [%{"name" => "x", "type_raw" => "int"}],
                  "returns_raw" => "int"
                },
                %{"parameters" => [%{"name" => "x", "type_raw" => "str"}], "returns_raw" => "str"}
              ],
              "parameters" => [%{"name" => "x", "type_raw" => "int | str"}],
              "returns_raw" => "int | str"
            },
            "Element.get" => %{
              "overloads" => [
                %{
                  "parameters" => [%{"name" => "key", "type_raw" => "str"}],
                  "returns_raw" => "str | None"
                },
                %{
                  "parameters" => [
                    %{"name" => "key", "type_raw" => "str"},
                    %{"name" => "default", "type_raw" => "_T"}
                  ],
                  "returns_raw" => "str | _T"
                }
              ],
              "parameters" => [%{"name" => "key", "type_raw" => "str"}],
              "returns_raw" => "str | None"
            }
          }
        },
        "mypy_oracle" => %{
          "results" => %{
            "sample_et.parse_xml" => %{
              "ok" => true,
              "overload_policy" => "monomorphic",
              "revealed_normalized" => ["sample_et.Element"],
              "warnings" => []
            },
            "sample_et.Element.get" => %{
              "ok" => true,
              "overload_policy" => "monomorphic",
              "revealed_normalized" => ["string | None"],
              "warnings" => []
            }
          }
        }
      },
      "symbols" => [
        %{
          "identity" => ["sample_et", "parse_xml"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["sample_et", "parse_xml"],
          "signatures" => [
            %{
              "parameters" => [
                %{
                  "name" => "src",
                  "kind" => "positional_only",
                  "type" => "unknown",
                  "default" => %{"status" => "missing"}
                }
              ],
              "returns" => "unknown"
            }
          ]
        },
        %{
          "identity" => ["sample_et", "Element", "get"],
          "kind" => "method",
          "activity" => "sync",
          "origin" => ["sample_et", "Element", "get"],
          "signatures" => [
            %{
              "parameters" => [
                %{
                  "name" => "key",
                  "kind" => "positional_or_keyword",
                  "type" => "unknown",
                  "default" => %{"status" => "missing"}
                },
                %{
                  "name" => "default",
                  "kind" => "positional_or_keyword",
                  "type" => "unknown",
                  "default" => %{"status" => "literal", "value" => nil}
                }
              ],
              "returns" => "unknown"
            }
          ]
        },
        %{
          "identity" => ["sample_et", "unverified_ov"],
          "kind" => "call",
          "activity" => "sync",
          "origin" => ["sample_et", "unverified_ov"],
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
          "identity" => ["sample_et", "coro_fn"],
          "kind" => "call",
          "activity" => "async",
          "origin" => ["sample_et", "coro_fn"],
          "signatures" => [%{"parameters" => [], "returns" => "unknown"}]
        },
        %{
          "identity" => ["sample_et", "gen_fn"],
          "kind" => "call",
          "activity" => "stream",
          "origin" => ["sample_et", "gen_fn"],
          "signatures" => [%{"parameters" => [], "returns" => "unknown"}]
        },
        %{
          "identity" => ["sample_et", "opaque_c"],
          "kind" => "call",
          "activity" => "unknown",
          "origin" => ["sample_et", "opaque_c"],
          "signatures" => "unknown"
        }
      ]
    }

    policy = %{
      resources: %{"sample_et.Element" => %{"kind" => "xml_element"}},
      types: %{
        ["sample_et", "parse_xml"] => {["string"], %{"handle" => "xml_element"}},
        ["sample_et", "Element", "get"] => {["string"], %{"option" => "string"}}
      }
    }

    lib = LinkedFrontend.library(:python, "Slice4.SampleET", [observed], policy)
    {:ok, snap} = Surface.plan([lib])
    by_route = Map.new(hd(snap.libraries).entries, &{&1.route, &1})

    # mypy-verified overloaded call + method succeed
    assert by_route[["sample_et", "parse_xml"]].status == "selected"
    assert by_route[["sample_et", "Element", "get"]].status == "selected"

    # Negative refusals carry distinct, specific reasons
    assert by_route[["sample_et", "unverified_ov"]].reason == "ambiguous_stub_overload"
    assert by_route[["sample_et", "coro_fn"]].reason == "unsupported_async_callable"
    assert by_route[["sample_et", "gen_fn"]].reason == "unsupported_stream_callable"
    assert by_route[["sample_et", "opaque_c"]].reason == "uninspectable_signature"

    # Generated exports bind receiver_type on call returning handle & keep positional_only out of keywords
    lib_sel =
      Map.put(lib, :preferred, [["sample_et", "parse_xml"], ["sample_et", "Element", "get"]])

    assert {:ok, [build]} = Surface.generate([lib_sel], :preferred)

    exports =
      Enum.find(build.guest, &String.ends_with?(&1.path, "exports.json")).source |> JSON.decode!()

    parse_row = Enum.find(exports, &(&1["name"] == "parse_xml"))
    assert parse_row["receiver_type"] == "Element"
    refute Map.has_key?(parse_row, "keywords")
    assert Enum.all?(parse_row["parameters"], &(&1["passing"] == "positional"))
    get_row = Enum.find(exports, &(&1["name"] == "element_get"))
    assert get_row["output"] == %{"option" => "string"}
    assert Enum.find(get_row["parameters"], &(&1["name"] == "default"))["passing"] == "keyword"
  end
end
