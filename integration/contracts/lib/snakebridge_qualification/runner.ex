defmodule SnakeBridge.Qualification.Runner do
  @moduledoc false
  alias SnakeBridge.Qualification.{Batch, Freeze, Manifest, Pipeline, Results}

  def run(batch_path, freeze_path, output) do
    frozen = Manifest.json!(freeze_path)
    host = Manifest.host!()
    batch = Manifest.json!(batch_path)
    Batch.host!(batch["host_inputs"][host])
    frozen = Freeze.bind(frozen, batch["host_inputs"][host])
    batch = Batch.validate!(batch, frozen, host)
    :ok = Freeze.verify!(frozen)
    root = fresh_directory!(output, frozen["source_roots"])
    host_input = host!(batch["host_inputs"][host], frozen)
    # This durable receipt records exposure before any case starts. A failed or
    # interrupted round cannot subsequently become a new blind selection.
    Manifest.write!(Path.join(root, "revealed.json"), %{
      "schema" => "snakebridge.ffi.exposure/1",
      "frozen_id" => frozen["frozen_id"],
      "batch" => batch["batch"],
      "host" => host,
      "batch_sha256" => Manifest.hash(Manifest.bytes!(batch_path)),
      "selector" => batch["selector"],
      "seed" => batch["seed"],
      "families" => Enum.map(batch["families"], & &1["upstream_family"])
    })

    families =
      Enum.map(
        batch["families"],
        &family(&1, host_input, root, fn ->
          Freeze.verify!(frozen)
          Freeze.verify_host!(frozen, host_input)
        end)
      )

    record =
      Results.seal(%{
        "schema" => "snakebridge.ffi.results/1",
        "frozen_id" => frozen["frozen_id"],
        "batch" => batch["batch"],
        "host" => host,
        "target" => Manifest.target!(),
        "seed" => batch["seed"],
        "selector_context" => batch["selector"]["context_id"],
        "source_identity" => Manifest.hash(Manifest.canonical(frozen["sources"])),
        "families" => families
      })

    Results.valid!(record)
    Manifest.write!(Path.join(root, "results.json"), record)
    record
  end

  def development(input_path, output) do
    input = Manifest.json!(input_path)

    Manifest.exact!(
      input,
      ~w(schema families host_inputs toolchains package_artifacts package_results)
    )

    "snakebridge.ffi.development/1" = input["schema"]

    for language <- ~w(python rust) do
      group = Enum.filter(input["families"], &(&1["language"] == language))

      true =
        length(group) >= 12 and
          length(group) == length(Enum.uniq_by(group, & &1["upstream_family"]))
    end

    Manifest.exact!(input["host_inputs"], ~w(linux windows))
    Enum.each(Map.values(input["host_inputs"]), &Batch.host!/1)
    Manifest.exact!(input["toolchains"], ~w(linux windows))

    for {_, pin} <- input["toolchains"] do
      Manifest.exact!(pin, ~w(path sha256))

      true =
        is_binary(pin["path"]) and byte_size(pin["path"]) in 1..4096 and
          Manifest.digest?(pin["sha256"])
    end

    native_host = Manifest.host!()
    tool_pin = input["toolchains"][native_host]
    true = Path.type(tool_pin["path"]) == :absolute
    Manifest.verify!(tool_pin)
    tools = Manifest.json!(tool_pin["path"])

    Manifest.exact!(
      tools,
      ~w(schema state host target native_identity host_id elixir otp tools python_environment rust_observer observer_environment)
    )

    true = tools["schema"] == "snakebridge.ffi.tools/1" and tools["state"] == "executed_passed"
    true = tools["host"] == native_host and tools["target"] == Manifest.target!()
    :ok = Manifest.verify_native_identity!(tools["native_identity"])
    true = tools["elixir"] == "1.20.5" and tools["otp"] == "29.1.2"
    frozen_tools = %{"toolchains" => %{native_host => tools}}

    host =
      Map.merge(
        input["host_inputs"][native_host],
        Map.take(input, ~w(package_artifacts package_results))
      )

    integrity = fn ->
      Manifest.verify!(tool_pin)
      :ok = Freeze.verify_host!(frozen_tools, host)
      package_receipt!(host)
    end

    :ok = integrity.()
    root = fresh_directory!(output, %{"snakebridge" => Path.expand("../..")})
    families = Enum.map(input["families"], &family(&1, host, root, integrity))
    :ok = integrity.()

    inventory = %{
      "schema" => "snakebridge.ffi.oracle-inventory/1",
      "host" => Manifest.host!(),
      "target" => Manifest.target!(),
      "input_sha256" => Manifest.hash(Manifest.bytes!(input_path)),
      "toolchain" => tool_pin,
      "status" =>
        if(Enum.all?(families, &Enum.all?(&1["cases"], fn c -> c["status"] == "passed" end)),
          do: "executed_passed",
          else: "executed_failed"
        ),
      "families" =>
        Enum.map(families, fn f ->
          Map.put(
            f,
            "status",
            if(Enum.all?(f["cases"], &(&1["status"] == "passed")),
              do: "executed_passed",
              else: "executed_failed"
            )
          )
        end)
    }

    Manifest.write!(Path.join(root, "oracle-inventory.json"), inventory)
    inventory
  end

  defp fresh_directory!(output, roots) do
    output = Path.expand(output)
    true = not File.exists?(output)

    allowed =
      case roots["snakebridge"] do
        nil ->
          false

        root ->
          String.starts_with?(
            output,
            Path.expand("integration/contracts/qualification/results", root) <> "/"
          )
      end

    unless allowed, do: Manifest.outside!(output, Map.values(roots))
    File.mkdir_p!(output)
    output
  end

  defp host!(host, frozen) do
    true = is_map(host) and host["target"] == Manifest.target!()
    true = is_binary(host["host_id"]) and Manifest.id?(host["host_id"])

    host =
      Map.merge(host, %{
        "package_artifacts" => frozen["package_artifacts"]["path"],
        "package_results" => frozen["package_results"]["path"]
      })

    :ok = Freeze.verify_host!(frozen, host)
    package_receipt!(host)
    host
  end

  defp package_receipt!(host) do
    _ =
      SnakeBridge.Qualification.PackageInputs.verify!(
        host["package_artifacts"],
        host["package_results"]
      )

    :ok
  end

  defp family(family, host, root, integrity) do
    true = family["language"] in ~w(python rust) and Manifest.id?(family["family"])
    package = family["package"]

    Manifest.verify!(%{
      "path" => Map.fetch!(package["archive"], Manifest.host!()),
      "sha256" => package["sha256"]
    })

    true =
      Enum.sort(Enum.map(family["cases"], & &1["role"])) == ~w(declared negative selection_only)

    true = length(Enum.uniq_by(family["cases"], & &1["id"])) == length(family["cases"])

    cases =
      for input <- family["cases"] do
        true = Manifest.id?(input["id"])
        true = is_map(input["entry"]) and is_map(input["scenario"]) and is_map(input["oracle"])
        Batch.scenario!(input["scenario"])
        work = Path.join([root, family["language"], family["family"], input["id"]])
        File.mkdir_p!(work)
        Manifest.write!(Path.join(work, "case.json"), input)
        run_case(input, family, host, work, integrity)
      end

    %{
      "language" => family["language"],
      "family" => family["family"],
      "upstream_family" => family["upstream_family"],
      "package_sha256" => package["sha256"],
      "cases" => cases
    }
  end

  defp run_case(input, family, host, work, integrity) do
    token = make_ref()
    stage = fn name -> send(self(), {:ffi_stage, token, name}) end

    base = %{
      "id" => input["id"],
      "role" => input["role"],
      "case_sha256" => Manifest.hash(Manifest.canonical(input)),
      "expected_reason" => input["expected_reason"],
      "expected_stage" => input["expected_stage"]
    }

    stage.("prerequisite")

    result =
      try do
        :ok = integrity.()
        observed = Pipeline.run(input, family, host, work, stage)
        stage.("integrity")
        :ok = integrity.()
        assess(input, observed)
      rescue
        error ->
          %{
            "status" => "failed",
            "hard_failure" => false,
            "observed" => %{"failure" => Exception.message(error) |> String.slice(0, 512)}
          }
      catch
        :throw, {:pipeline_failure, phase, reason} ->
          %{
            "status" => "failed",
            "hard_failure" => phase in ~w(launch call cleanup),
            "observed" => %{"stage" => phase, "reason" => reason}
          }

        kind, _ ->
          %{
            "status" => "failed",
            "hard_failure" => true,
            "observed" => %{"failure" => to_string(kind)}
          }
      end

    phases = stages(token, [])
    # Unexpected exceptions after launch are hard failures even if the outer
    # command could not return an observation. They never become typed negatives.
    result =
      if result["status"] != "passed" and Enum.any?(phases, &(&1 in ~w(launch call cleanup))),
        do: Map.put(result, "hard_failure", true),
        else: result

    stages =
      Enum.with_index(phases)
      |> Enum.map(fn {name, index} ->
        %{
          "stage" => name,
          "status" =>
            if(index == length(phases) - 1 and result["status"] != "passed",
              do: "failed",
              else: "passed"
            )
        }
      end)

    receipt = base |> Map.merge(result) |> Map.put("stages", stages)
    Manifest.write!(Path.join(work, "result.json"), receipt)
    receipt
  end

  defp stages(token, acc) do
    receive do
      {:ffi_stage, ^token, stage} -> stages(token, [stage | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  def assess(input, {:refused, stage, reason, expected}) do
    clean =
      empty_effects?(expected["effects"]) and expected["cleanup"] == "complete" and
        expected["live_objects"] == 0

    passed =
      input["role"] == "negative" and stage == input["expected_stage"] and
        reason == input["expected_reason"] and clean

    %{
      "status" => if(passed, do: "passed", else: "failed"),
      "hard_failure" => false,
      "observed" => %{
        "status" => "refused",
        "stage" => stage,
        "reason" => reason,
        "effects" => 0,
        "effect_match" => clean,
        "cleanup" => "complete",
        "live_objects" => 0
      }
    }
  end

  def assess(input, %{observed: actual, expected: expected} = pipeline) do
    effects = actual["effects"] == expected["effects"]
    cleanup = actual["cleanup"] == "complete" and actual["live_objects"] == 0
    values = actual["values"] == expected["values"]

    negative =
      case actual["values"] do
        [%{"status" => "rejected", "error" => %{"code" => reason}}] ->
          input["role"] == "negative" and input["expected_stage"] == "call" and
            input["expected_reason"] == reason and empty_effects?(actual["effects"])

        _ ->
          false
      end

    passed = cleanup and effects and if(input["role"] == "negative", do: negative, else: values)

    observed = %{
      "status" => if(negative, do: "refused", else: "completed"),
      "value_match" => values,
      "effect_match" => effects,
      "cleanup" => actual["cleanup"],
      "live_objects" => actual["live_objects"],
      "effects" =>
        if(empty_effects?(actual["effects"]), do: 0, else: map_size(actual["effects"])),
      "stage" => "call",
      "reason" => input["expected_reason"],
      "plan_id" => pipeline.plan_id,
      "native_command" => pipeline.native_command,
      "guest_command" => pipeline.guest_command,
      "artifacts" => pipeline.artifacts
    }

    %{
      "status" => if(passed, do: "passed", else: "failed"),
      "hard_failure" =>
        not cleanup or not effects or (input["role"] != "negative" and not values),
      "observed" => observed
    }
  end

  defp empty_effects?(effects),
    do: is_map(effects) and Enum.all?(effects, fn {_key, value} -> value == "" end)
end
