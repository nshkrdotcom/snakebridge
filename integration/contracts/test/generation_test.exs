defmodule Reference.GenerationTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Compiler.Surface
  alias Snakepit.Core.Catalog
  @moduletag :consumer
  setup context do
    if context[:scratch] do
      dir =
        Path.join(
          System.tmp_dir!(),
          "sb-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
        )

      File.mkdir!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{tmp_dir: dir}
    else
      :ok
    end
  end

  @root Path.expand("../fixtures", __DIR__)
  @sdk Path.expand("../../../native/crates/guest/src/lib.rs", __DIR__)

  defp specs do
    for {language, name} <- [python: "Preview.Python", rust: "Preview.Rust"] do
      obs = Path.join(@root, "#{language}.json") |> File.read!() |> JSON.decode!()
      %{language: language, module: name, observation: obs}
    end
  end

  @tag :scratch
  test "preparation rechecks immutable sources before and after compilation", %{tmp_dir: dir} do
    inputs = specs()
    {:ok, plan} = Surface.plan(inputs)
    destination = Path.join(dir, "prepared")

    run = fn compile ->
      SnakeBridge.Build.prepare(inputs, destination, :preferred, plan.id, compile)
    end

    assert {:ok, names} = run.(& &1.report.module)
    assert {:ok, ^names} = run.(& &1.report.module)

    assert {:error, {:generation_changed, _}} =
             run.(fn build ->
               for file <- build.elixir,
                   do: File.write!(Path.join([destination, "lib", file.path]), "# edited")
             end)

    assert {:error, {:generation_changed, _}} = run.(fn _ -> flunk("compiled altered source") end)
  end

  @tag :scratch
  test "B1 preferred is small, full accounts for nested exports and docs survive compilation", %{
    tmp_dir: dir
  } do
    preferred = Path.join(dir, "preferred")
    full = Path.join(dir, "full")
    assert {:ok, _} = SnakeBridge.Build.libraries(specs(), preferred)
    assert {:ok, _} = SnakeBridge.Build.libraries(specs(), full, :full)

    for {mod, primary, nested} <- [
          {Preview.Python, {:describe, 3}, {:counter_add, 4}},
          {Preview.Rust, {:increment, 2}, {:nested_invert, 2}}
        ] do
      for path <- [preferred, full] do
        file = Path.join([path, "lib", Macro.underscore(mod) <> ".ex"])
        [{^mod, beam}] = Code.compile_file(file)

        try do
          assert {:ok, catalog} = SnakeBridge.Authority.catalog("consumer", "release", [mod])
          assert Catalog.bindings(catalog) == mod.__snakebridge_bindings__()
          assert {:ok, {^mod, [{~c"Docs", docs}]}} = :beam_lib.chunks(beam, [~c"Docs"])
          assert {:docs_v1, _, _, _, %{"en" => _}, _, entries} = :erlang.binary_to_term(docs)

          visible =
            for {{:function, name, arity}, _, _, %{"en" => doc}, _} <- entries,
                byte_size(doc) > 0,
                do: {name, arity}

          assert primary in visible
          # Full accounts for receiver routes but cannot expose them yet.
          supported_nested = path == full and mod == Preview.Rust
          assert nested in visible == supported_nested
          assert function_exported?(mod, elem(nested, 0), elem(nested, 1)) == supported_nested
        after
          :code.delete(mod)
          :code.purge(mod)
        end
      end
    end
  end

  @tag :scratch
  test "B1 order-independent sources and no partial publication on collision", %{tmp_dir: dir} do
    alias SnakeBridge.Compiler.Static
    rows = [~w(sqrt math sqrt i64 float), ~w(factorial math factorial i64 i64)]

    evidence =
      Map.new(rows, fn [name, library, symbol, input, output] ->
        {name,
         %{
           "source_sha256" => String.duplicate("a", 64),
           "callable" => %{"module" => library, "path" => [symbol]},
           "declared" => %{"input" => input, "output" => output},
           "signature" => "observed",
           "accepted" => true
         }}
      end)

    {source, exports} = Static.python("Reviewed", rows, evidence)
    assert {^source, ^exports} = Static.python("Reviewed", Enum.reverse(rows), evidence)

    {other, table} =
      Static.python(
        "Reviewed",
        rows,
        put_in(evidence, ["sqrt", "source_sha256"], String.duplicate("b", 64))
      )

    refute other == source

    assert Enum.map(JSON.decode!(table), & &1["ref"]) ==
             Enum.map(JSON.decode!(exports), & &1["ref"])

    assert {:error, {:duplicate_export, _}} = Static.python("Reviewed", rows ++ rows, evidence)

    assert {:error, {:unsupported_type, "sqrt"}} =
             Static.python("Reviewed", [~w(sqrt math sqrt ptr float)], evidence)

    assert {:error, :ambiguous_dispatch_pair} =
             Static.python(
               "Reviewed",
               [hd(rows), ~w(alias_sqrt math sqrt i64 float)],
               Map.put(evidence, "alias_sqrt", evidence["sqrt"])
             )

    assert {:error, {:duplicate_export, _}} =
             Static.python(
               "Reviewed",
               [hd(rows), ~w(sqrt_outcome math factorial i64 i64)],
               Map.put(evidence, "sqrt_outcome", evidence["factorial"])
             )

    function = %{
      "args" => ["i64"],
      "hidden" => false,
      "deprecated" => false,
      "source_sha256" => evidence["sqrt"]["source_sha256"]
    }

    [plain, fallible] =
      for output <- ["i64", "Result<i64,String>"] do
        {_, data, _} =
          Static.rust("Reviewed", %{"lib::test" => Map.put(function, "result", output)}, %{})

        hd(JSON.decode!(data))
      end

    refute plain["binding_id"] == fallible["binding_id"]
    refute plain["ref"]["interface_id"] == fallible["ref"]["interface_id"]
    [python, rust] = specs()
    reverse = update_in(python.observation["symbols"], &Enum.reverse/1)
    assert {:ok, first} = SnakeBridge.Build.libraries(specs(), Path.join(dir, "a"))
    assert {:ok, second} = SnakeBridge.Build.libraries([reverse, rust], Path.join(dir, "b"))
    assert first.files == second.files
    bad = Path.join(dir, "bad")
    assert {:error, _} = SnakeBridge.Build.libraries([python, python], bad)
    refute File.exists?(Path.join(bad, "inventory.json"))
  end

  test "B1 better discovery preserves the public API until positional arguments are approved" do
    [python, _] = specs()

    sig = %{
      "parameters" => [%{"name" => "value", "kind" => "positional_only"}],
      "provenance" => %{"source" => "recorded"}
    }

    fixed = put_in(python, [:observation, "symbols", Access.at(0), "signatures"], [sig])
    assert {:ok, plan} = Surface.plan([python])
    [review] = Surface.review(plan).libraries
    assert {:ok, [stable]} = Surface.generate([Map.put(fixed, :public_api, review.public_api)])
    assert {"describe", 3} in hd(stable.elixir).exports

    positional =
      Enum.map(review.public_api, fn
        %{"name" => "describe"} = row -> %{row | "arguments" => "positional", "arities" => [2]}
        row -> row
      end)

    assert {:error, _} = Surface.generate([Map.put(python, :public_api, positional)])
    assert {:ok, [build]} = Surface.generate([Map.put(fixed, :public_api, positional)])
    assert {"describe", 2} in hd(build.elixir).exports
    assert hd(build.elixir).source =~ "@spec describe("
    table = JSON.decode!(hd(build.guest).source)
    assert table["generation_id"] == build.generation_id

    assert Enum.any?(
             table["exports"],
             &(&1["path"] == ["describe"] and is_binary(&1["operation_id"]) and
                 is_binary(&1["interface_id"]) and is_binary(&1["binding_id"]))
           )
  end

  test "B0 only qualified mappings share an interface, never a native binding" do
    alias SnakeBridge.Compiler.OperationIR

    rows =
      for {spec, route} <-
            Enum.zip(specs(), [["reference_guest", "echo"], "reference_guest::echo"]) do
        spec =
          spec
          |> Map.put(:preferred, [route])
          |> Map.update!(:observation, &Map.put(&1, "library_origin", "fixture"))

        assert {:ok, [direct]} = Surface.generate([spec])
        [{pair, native}] = Map.to_list(direct.bindings)

        eq = %OperationIR.Equivalence{
          family: "fixture",
          item: "echo",
          kind: :call,
          projection: "text",
          semantic: %{input: :utf8, output: :utf8, effects: :none},
          qualification_id: "review-1",
          native_binding_id: native
        }

        stale = %{eq | native_binding_id: "unreviewed"}
        assert {:error, _} = Surface.generate([Map.put(spec, :equivalences, %{route => stale})])
        assert {:ok, [shared]} = Surface.generate([Map.put(spec, :equivalences, %{route => eq})])
        [{contract, binding}] = Map.to_list(shared.bindings)
        # Both independently installed releases lower exactly the same input.
        [{mod, _}] = Code.compile_string(hd(shared.elixir).source)

        try do
          alias Snakepit.Core.{Authority, Invocation, Request, Trace}
          {:ok, catalog} = SnakeBridge.Authority.catalog("fixture-#{binding}", "release", [mod])

          req = %Request{
            operation: %Invocation{ref: contract, input: %{"arg0" => "λ"}},
            request_id: "intent",
            attempt_id: "attempt",
            budget_ms: 500,
            trace: %Trace{trace_id: "trace", span_id: "span"}
          }

          assert {:ok, selected} = Authority.prepare(catalog, req, %{})
          assert selected.definition.result == :copy
          assert selected.definition.binding_id == binding
          assert selected.operation.ref == contract
          assert selected.operation.payload["args"] == ["λ"]

          assert selected.operation.namespace ==
                   if(spec.language == :rust,
                     do: "snakebridge.rust/1",
                     else: "snakebridge.python/2"
                   )
        after
          :code.delete(mod)
          :code.purge(mod)
        end

        {pair, contract, binding}
      end

    [{py, common, a}, {rust, other, b}] = rows
    refute py == rust
    assert common == other
    refute a == b
  end

  test "a pinned review detects growth, and empty preferred never widens" do
    [python, rust] = specs()
    assert {:ok, snapshot} = Surface.plan([python, rust])
    review = Surface.review(snapshot)
    assert Enum.all?(review.libraries, &(&1.identity_encoding == "snakebridge.semantic/1"))
    refute Map.has_key?(review, :emission)

    changed =
      put_in(rust.observation["functions"]["reference_guest::extra"], %{
        "args" => [],
        "result" => "bool"
      })

    assert {:error, :plan_changed} =
             Surface.generate([python, changed], :preferred, review.id)

    assert {:error, {:review_required, _}} =
             Surface.generate([Map.put(python, :preferred, [])])
  end

  test "full reports unsupported candidates and prose changes leave the interface intact" do
    [python, rust] = specs()

    unsupported =
      put_in(rust.observation["functions"]["reference_guest::borrow"], %{
        "args" => ["&str"],
        "result" => "bool"
      })

    assert {:ok, [build]} = Surface.generate([unsupported], :full)

    assert Enum.any?(
             build.report.entries,
             &(&1.route == "reference_guest::borrow" and &1.status == "unsupported")
           )

    changed = put_in(python, [:observation, "symbols", Access.at(0), "doc"], "New description")
    assert {:ok, [first]} = Surface.generate([python])
    assert {:ok, [second]} = Surface.generate([changed])
    assert first.interfaces == second.interfaces
    refute first.report.docs_id == second.report.docs_id

    extra =
      put_in(rust.observation["functions"]["reference_guest::extra"], %{
        "args" => [],
        "result" => "bool",
        "doc" => ""
      })

    assert {:ok, [base]} = Surface.generate([rust], :full)
    assert {:ok, [grown]} = Surface.generate([extra], :full)
    assert MapSet.subset?(MapSet.new(base.interfaces), MapSet.new(grown.interfaces))
    refute base.generation_id == grown.generation_id

    {:ok, renamed} =
      SnakeBridge.Compiler.Rust.generate(
        rust.observation,
        [%{path: "reference_guest::increment", name: "add_one"}],
        module: "Other.Namespace"
      )

    assert hd(renamed.interfaces) in base.interfaces
  end

  test "B0 a changed dependency signature requires review and preserves unrelated calls" do
    alias SnakeBridge.Compiler.Integration
    [_, rust] = specs()

    changed =
      put_in(rust.observation["functions"]["reference_guest::increment"]["result"], "bool")

    {:ok, plan} = Surface.plan([rust])
    %{id: pin} = Surface.review(plan)
    before = Surface.review(plan)
    stored = before |> JSON.encode!() |> JSON.decode!()
    assert [] == Integration.semantic_diff(stored, before)
    assert {:error, :plan_changed} = Surface.generate([changed], :preferred, pin)
    {:ok, updated} = Surface.plan([changed])
    changes = Integration.semantic_diff(stored, Surface.review(updated))

    assert [%{before: [%{"operation" => old}], after: [%{"operation" => new}]}] =
             Enum.filter(changes, &(&1.group == :operation))

    refute Enum.any?(changes, &(&1.group == :public))

    assert old["operation_id"] == new["operation_id"]
    refute old["interface_id"] == new["interface_id"]
  end

  @tag :scratch
  @tag :slow
  @tag timeout: 120_000
  test "B1 compile and exercise the actual Rust output with its public SDK", %{tmp_dir: dir} do
    path = Path.join(dir, "release")
    assert {:ok, %{files: files}} = SnakeBridge.Build.libraries(specs(), path, :full)
    [guest] = for %{path: file} <- files, Path.extname(file) == ".rs", do: file
    File.cp!(Path.join(path, guest), Path.join(dir, "generated.rs"))

    libs =
      for {name, src} <- [
            {"snakebridge_guest", @sdk},
            {"reference_guest", Path.join(@root, "reference_guest.rs")}
          ] do
        out = Path.join(dir, "lib#{name}.rlib")

        run!(
          "rustc",
          ["--edition=2021", "--crate-type=rlib", "--crate-name", name, src, "-o", out],
          dir
        )

        ["--extern", "#{name}=#{out}"]
      end

    File.cp!(Path.join(@root, "dispatch.rs"), Path.join(dir, "dispatch.rs"))

    args = ["--edition=2021", "--test", "dispatch.rs"] ++ List.flatten(libs)

    bin =
      if System.get_env("SUB_DEV_SIGNING") == "required" do
        bin = Path.join(System.fetch_env!("CARGO_TARGET_DIR"), Path.basename(dir) <> ".exe")
        on_exit(fn -> File.rm(bin) end)

        run!(
          System.fetch_env!("RUSTC_WRAPPER"),
          [System.find_executable("rustc"), "--error-format=json", "--json=artifacts", "-o", bin] ++
            args,
          dir
        )

        bin
      else
        bin =
          Path.join(
            dir,
            if(match?({:win32, _}, :os.type()), do: "dispatch.exe", else: "dispatch")
          )

        run!("rustc", ["-o", bin] ++ args, dir)
        bin
      end

    run!(bin, [], dir)
  end

  defp run!(exe, args, dir) do
    {output, status} = System.cmd(exe, args, cd: dir, stderr_to_stdout: true)
    assert status == 0, output
  end

  test "B1 declared records and scoped streams preserve meaning through review" do
    alias SnakeBridge.Compiler.OperationIR

    summary =
      {:record, "Summary", [{"count", :required, :i64}, {"label", :omittable, {:option, :utf8}}]}

    error = {:variant, "Failure", [{"missing", :unit}, {"detail", :utf8}]}

    base = %{
      parameters: [{"input", :required, :bytes}],
      receiver: nil,
      result: {:result, summary, error},
      activity: :unary,
      effects: :read,
      errors: :outcome,
      cancellation: :no_rollback
    }

    stream = %{
      direction: :output,
      item: summary,
      loss: :explicit_gap,
      ordering: :ordered,
      termination: :cooperative
    }

    method = %{
      base
      | receiver: {:resource, "Reader", :scope, :borrow_mut},
        activity: stream,
        result: :unit
    }

    for {lang, signature, item} <- [{:rust, base, "summary"}, {:python, method, "Reader.scan"}] do
      evidence = %{origin: "reference", item: item, reviewed: signature}
      assert {:ok, ir} = OperationIR.declared(lang, signature, evidence)
      assert %{schema: "snakebridge.schema/1", semantic: semantic} = OperationIR.review(ir)

      assert semantic["activity"] ==
               if(lang == :rust,
                 do: "unary",
                 else: %{
                   "direction" => "output",
                   "item" => [
                     "record",
                     "Summary",
                     [["count", "required", "i64"], ["label", "omittable", ["option", "utf8"]]]
                   ],
                   "loss" => "explicit_gap",
                   "ordering" => "ordered",
                   "termination" => "cooperative"
                 }
               )

      assert {:error, _} =
               OperationIR.declared(lang, %{signature | result: :unsupported}, evidence)
    end
  end
end
