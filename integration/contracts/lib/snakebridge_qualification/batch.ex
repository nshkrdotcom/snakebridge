defmodule SnakeBridge.Qualification.Batch do
  @moduledoc false
  alias SnakeBridge.Qualification.Manifest

  @entry_keys ~w(language module profile runtime_observation modules environment executable manifest cargo_target preferred python_version handler guest_transport dependency_alias features default_features types conversions rename resources bounded_read json_documents keywords consume ignore_variadic alternatives receivers monomorphize allow_deprecated exclude public_api windows_signing)
  def validate!(batch, frozen, host) do
    Manifest.exact!(batch, ~w(schema batch frozen_id selector seed families host_inputs))
    "snakebridge.ffi.batch/1" = batch["schema"]
    true = batch["batch"] in [1, 2] and batch["frozen_id"] == frozen["frozen_id"]
    true = is_integer(batch["seed"]) and batch["seed"] >= 0

    selector =
      batch["selector"]
      |> Manifest.exact!(
        ~w(context_id role selected_after_frozen_id commitment_sha256 exposure_ledger)
      )

    true =
      selector["role"] == "independent_selector" and
        selector["selected_after_frozen_id"] == frozen["frozen_id"]

    true =
      Manifest.id?(selector["context_id"]) and Manifest.digest?(selector["commitment_sha256"])

    true = Manifest.hash(Manifest.canonical(batch["families"])) == selector["commitment_sha256"]
    exposed = Manifest.json!(selector["exposure_ledger"])
    true = exposed["schema"] == "snakebridge.ffi.exposure/1" and is_list(exposed["families"])
    true = Enum.all?(exposed["families"], &Manifest.id?/1)

    previous =
      Enum.flat_map(frozen["exposed_rounds"], fn receipt ->
        Manifest.verify!(receipt)
        Map.fetch!(Manifest.json!(receipt["path"]), "families")
      end)

    true =
      is_map(batch["host_inputs"]) and
        Enum.sort(Map.keys(batch["host_inputs"])) == ~w(linux windows)

    Enum.each(Map.values(batch["host_inputs"]), &host!/1)
    families = batch["families"]
    true = is_list(families) and length(families) == 20

    for language <- ~w(python rust) do
      group = Enum.filter(families, &(&1["language"] == language))
      true = length(group) == 10
      names = Enum.map(group, & &1["upstream_family"])
      true = Enum.uniq(names) == names

      true =
        MapSet.disjoint?(
          MapSet.new(names),
          MapSet.new(frozen["development_families"][language] ++ exposed["families"] ++ previous)
        )

      for family <- group do
        Manifest.exact!(family, ~w(language family upstream_family package cases))
        true = Manifest.id?(family["family"]) and Manifest.id?(family["upstream_family"])

        package =
          family["package"] |> Manifest.exact!(~w(name version source license archive sha256))

        true =
          Manifest.id?(package["name"]) and is_binary(package["version"]) and
            byte_size(package["version"]) in 1..128

        true = is_binary(package["source"]) and byte_size(package["source"]) in 1..4096

        true =
          Manifest.digest?(package["sha256"]) and is_binary(package["license"]) and
            byte_size(package["license"]) in 1..256

        true = Enum.sort(Map.keys(package["archive"])) == ~w(linux windows)
        Manifest.verify!(%{"path" => package["archive"][host], "sha256" => package["sha256"]})
        cases = family["cases"]

        true =
          is_list(cases) and
            Enum.sort(Enum.map(cases, & &1["role"])) == ~w(declared negative selection_only)

        for c <- cases do
          Manifest.exact!(c, ~w(id role entry oracle scenario expected_reason expected_stage))
          true = Manifest.id?(c["id"])
          true = c["entry"]["language"] == language and c["entry"]["profile"] == "linked"
          true = Map.keys(c["entry"]) -- @entry_keys == []
          true = SnakeBridge.Compiler.module?(c["entry"]["module"])

          true =
            SnakeBridge.Compiler.Deployment.policy?(
              language,
              "snakebridge.owned/3",
              c["entry"]["handler"]
            )

          true = is_list(c["entry"]["preferred"]) and length(c["entry"]["preferred"]) in 1..4096
          true = is_boolean(Map.get(c["entry"], "default_features", true))
          scenario!(c["scenario"])

          if c["role"] == "negative" do
            true = Manifest.id?(c["expected_reason"]) and c["expected_stage"] in ~w(review call)
          else
            true = is_nil(c["expected_reason"]) and is_nil(c["expected_stage"])
          end

          if c["role"] == "selection_only" do
            true =
              Map.keys(c["entry"]) --
                ~w(language module profile runtime_observation modules environment executable manifest cargo_target preferred python_version handler guest_transport dependency_alias features default_features) ==
                []
          end

          oracle = c["oracle"] |> Manifest.exact!(~w(source_sha256 argv hosts))

          true =
            Manifest.digest?(oracle["source_sha256"]) and is_list(oracle["argv"]) and
              length(oracle["argv"]) <= 64

          true = Enum.sort(Map.keys(oracle["hosts"])) == ~w(linux windows)

          for {native_host, installed} <- oracle["hosts"] do
            Manifest.exact!(
              installed,
              ~w(source executable executable_sha256 pre_reveal_receipt pre_reveal_sha256)
            )

            true =
              Manifest.digest?(installed["executable_sha256"]) and
                Manifest.digest?(installed["pre_reveal_sha256"])

            if native_host == host do
              Manifest.verify!(%{
                "path" => installed["source"],
                "sha256" => oracle["source_sha256"]
              })

              Manifest.verify!(%{
                "path" => installed["pre_reveal_receipt"],
                "sha256" => installed["pre_reveal_sha256"]
              })

              receipt = Manifest.json!(installed["pre_reveal_receipt"])

              true =
                receipt["schema"] == "snakebridge.ffi.oracle/1" and
                  receipt["status"] == "executed_passed"

              true = receipt["host"] == host and receipt["target"] == Manifest.target!()

              true =
                receipt["source_sha256"] == oracle["source_sha256"] and
                  receipt["package_sha256"] == package["sha256"]

              true = receipt["executable_sha256"] == installed["executable_sha256"]

              true =
                receipt["frozen_id"] == frozen["frozen_id"] and
                  receipt["selector_context"] == selector["context_id"]
            end
          end
        end
      end
    end

    batch
  end

  def host!(value) when is_map(value) do
    required =
      ~w(host_id target cargo elixir mix python rustc rust_observer python_environment principal)

    true = Map.keys(value) -- (required ++ ~w(source_roots frozen_inputs windows_signing)) == []
    true = required -- Map.keys(value) == []
    true = Manifest.id?(value["host_id"])

    true =
      value["target"] in ~w(x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-pc-windows-msvc aarch64-pc-windows-msvc)

    for name <- ~w(cargo elixir mix python rustc rust_observer python_environment),
        do: true = is_binary(value[name]) and byte_size(value[name]) in 1..4096

    Manifest.exact!(value["principal"], ~w(kind subject tenant delegation_id))
    value
  end

  def scenario!(value) do
    Manifest.exact!(value, ~w(steps effect_files))
    true = is_list(value["steps"]) and length(value["steps"]) in 1..128
    true = is_list(value["effect_files"]) and length(value["effect_files"]) <= 64

    true =
      Enum.all?(value["effect_files"], &Manifest.id?/1) and
        Enum.uniq(value["effect_files"]) == value["effect_files"]

    for step <- value["steps"] do
      case step["kind"] do
        "open_scope" ->
          Manifest.exact!(step, ~w(kind))

        "close_scope" ->
          Manifest.exact!(step, ~w(kind))

        "release" ->
          Manifest.exact!(step, ~w(kind handle))
          true = Manifest.id?(step["handle"])

        "call" ->
          Manifest.exact!(step, ~w(kind id function args save))

          true =
            Manifest.id?(step["id"]) and is_binary(step["function"]) and
              Regex.match?(~r/\A[a-z][a-z0-9_]*_outcome\z/, step["function"])

          true = is_list(step["args"]) and length(step["args"]) <= 64
          true = is_nil(step["save"]) or Manifest.id?(step["save"])

        _ ->
          raise ArgumentError, "unrecognized frozen scenario action"
      end
    end

    value
  end
end
