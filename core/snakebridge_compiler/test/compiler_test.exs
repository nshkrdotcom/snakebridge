defmodule SnakeBridge.CompilerTest do
  use ExUnit.Case, async: true

  alias SnakeBridge.Compiler

  defp observation(name, kind \\ "call") do
    %{
      "identity" => ["fixture", name],
      "route" => %{"module" => "fixture", "path" => [name]},
      "kind" => kind,
      "provenance" => %{"source" => "recorded", "revision" => "fixture-1"},
      "signatures" => [
        %{
          "provenance" => %{"source" => "runtime"},
          "parameters" => [
            %{"name" => "value", "kind" => "positional_or_keyword"},
            %{
              "name" => "option",
              "kind" => "keyword_only",
              "default" => %{"status" => "literal", "value" => nil}
            }
          ]
        }
      ],
      "doc" => ~S|Literal """ and #{not_interpolation} and a backslash | <> <<92>>
    }
  end

  defp normalize(symbols) do
    Compiler.normalize(%{"schema" => "snakebridge.observation/2", "symbols" => symbols})
  end

  test "a single sorted plan owns emitted exports and literal documentation" do
    a = observation("echo")
    b = observation("repeat")
    assert {:ok, symbols} = normalize([a, b])

    selections = [
      %{module: "Example.Bindings", name: "echo", identity: ["fixture", "echo"]},
      %{module: "Example.Bindings", name: "repeat", identity: ["fixture", "repeat"]}
    ]

    assert {:ok, plan} = Compiler.plan(symbols, selections)
    assert {:ok, ^plan} = Compiler.plan(Enum.reverse(symbols), Enum.reverse(selections))
    assert {:ok, [artifact]} = Compiler.emit(plan)

    assert artifact.exports == [
             {"echo", 3},
             {"echo_outcome", 3},
             {"repeat", 3},
             {"repeat_outcome", 3}
           ]

    assert {:ok, _ast} = Code.string_to_quoted(artifact.source)
    assert :ok = Compiler.verify_exports(plan, %{"Example.Bindings" => artifact.exports})

    assert {:error, {:export_mismatch, _}} =
             Compiler.verify_exports(plan, %{"Example.Bindings" => [{"echo", 2}]})
  end

  test "unknown shape differs from zero arguments and disjoint overloads are retained" do
    unknown = observation("unknown") |> Map.put("signatures", "unknown")
    zero = observation("zero") |> put_in(["signatures", Access.at(0), "parameters"], [])
    overloaded = observation("overloaded")
    first = hd(overloaded["signatures"])

    second = %{
      "provenance" => %{"source" => "stub", "location" => "fixture.pyi"},
      "parameters" => [%{"name" => "transform", "kind" => "keyword_only"}],
      "returns" => %{"kind" => "opaque", "identity" => ["fixture", "Result"]}
    }

    overloaded = Map.put(overloaded, "signatures", [first, second])
    assert {:ok, [a, b, c]} = normalize([unknown, zero, overloaded])
    assert a.signatures == :unknown
    assert hd(b.signatures).parameters == []
    assert length(c.signatures) == 2
    assert hd(c.signatures).parameters |> Enum.at(1) |> Map.fetch!(:default) == {:literal, nil}
    assert hd(c.signatures).parameters |> hd() |> Map.fetch!(:default) == :missing
  end

  test "descriptor semantics preserve static self and explicit instance receivers" do
    static = observation("static", "static_method")

    static =
      put_in(static, ["signatures", Access.at(0), "parameters", Access.at(0), "name"], "self")

    method =
      observation("method", "method")
      |> Map.put("identity", ["fixture", "Example", "method"])
      |> Map.put("route", %{"module" => "fixture", "path" => ["Example", "method"]})

    assert {:ok, [a, b]} = normalize([static, method])
    assert hd(hd(a.signatures).parameters).name == "self"

    selections = [
      %{module: "Example.Methods", name: "static", identity: a.identity},
      %{module: "Example.Methods", name: "method", identity: b.identity}
    ]

    assert {:ok, plan_both} = Compiler.plan([a, b], selections)
    assert {:ok, [artifact_both]} = Compiler.emit(plan_both)
    assert {"static", 3} in artifact_both.exports
    assert {"method", 4} in artifact_both.exports
    assert {:ok, plan} = Compiler.plan([a], [hd(selections)])
    assert {:ok, [artifact]} = Compiler.emit(plan)
    assert artifact.exports == [{"static", 3}, {"static_outcome", 3}]
    assert {:ok, _ast} = Code.string_to_quoted(artifact.source)
  end

  test "invalid selection never silently overwrites exports or accepts a missing observation" do
    assert {:ok, symbols} = normalize([observation("echo")])
    one = %{module: "Example.Bindings", name: "echo", identity: ["fixture", "echo"]}
    assert {:error, {:duplicate_export, _}} = Compiler.plan(symbols, [one, one])

    assert {:error, {:missing_observation, _}} =
             Compiler.plan(symbols, [%{one | identity: ["fixture", "missing"]}])

    assert {:error, :invalid_selection} = Compiler.plan(symbols, [%{one | name: "end"}])
  end

  test "invalid parameter order and unknown observation versions fail at normalization" do
    bad = observation("bad")

    bad =
      put_in(bad, ["signatures", Access.at(0), "parameters"], [
        %{
          "name" => "optional",
          "kind" => "positional_only",
          "default" => %{"status" => "present_unknown"}
        },
        %{"name" => "required", "kind" => "positional_or_keyword"}
      ])

    assert {:error, {:invalid_parameter_shape, _}} = normalize([bad])

    assert {:error, :unsupported_observation_schema} =
             Compiler.normalize(%{"schema" => "snakebridge.observation/99", "symbols" => []})
  end

  test "environment evidence is bounded data and unknown evidence remains explicit" do
    assert {:ok, "unknown"} = Compiler.environment(%{"symbols" => []})

    assert {:error, :invalid_environment} =
             Compiler.environment(%{"environment" => %{"path" => "/host/python"}})

    evidence = %{
      "schema" => "snakebridge.environment/1",
      "observer" => %{
        "name" => "snakebridge_observe",
        "version" => "1.0.0",
        "content_sha256" => "unknown"
      },
      "python" => %{
        "implementation" => "cpython",
        "version" => "3.12.0",
        "cache_tag" => "cpython-312",
        "platform" => "linux-x86_64",
        "soabi" => "cpython-312-x86_64-linux-gnu"
      },
      "modules" => [
        %{
          "identity" => ["fixture"],
          "origin" => "file",
          "content_sha256" => String.duplicate("a", 64)
        }
      ],
      "manifest_sha256" => "unknown",
      "stubs" => "not_observed"
    }

    assert {:ok, ^evidence} = Compiler.environment(%{"environment" => evidence})

    assert {:error, :invalid_environment} =
             Compiler.environment(%{"environment" => Map.put(evidence, "manifest_sha256", "bad")})
  end
end
