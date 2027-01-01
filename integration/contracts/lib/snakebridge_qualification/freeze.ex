defmodule SnakeBridge.Qualification.Freeze do
  @moduledoc false
  alias SnakeBridge.Qualification.{Manifest, Command}

  @keys ~w(schema source_roots policy protocol package_artifacts package_results lockfiles toolchains oracle_inventory development_families exposed_rounds)
  @tools ~w(cargo elixir mix python rustc)

  def capture_tools(path, output) do
    input =
      Manifest.json!(path)
      |> Manifest.exact!(
        ~w(schema host_id tools rust_observer python_environment observer_environment)
      )

    "snakebridge.ffi.tools-inputs/1" = input["schema"]
    runtime!()
    true = Manifest.id?(input["host_id"]) and Enum.sort(Map.keys(input["tools"])) == @tools

    tools =
      Map.new(input["tools"], fn {name, configured} ->
        Manifest.exact!(configured, ~w(executable args))

        executable =
          System.find_executable(configured["executable"]) ||
            raise "required native tool unavailable"

        result =
          Command.run(Path.expand(executable), configured["args"], File.cwd!(), 10_000, 65_536)

        true = result.status == "passed"
        version!(name, result.output)

        {name,
         %{
           "executable" => Path.expand(executable),
           "sha256" => result.executable_sha256,
           "argv" => configured["args"],
           "observation" => result.output
         }}
      end)

    native = Manifest.native_identity!()

    record = %{
      "schema" => "snakebridge.ffi.tools/1",
      "state" => "executed_passed",
      "host" => Manifest.host!(),
      "target" => native["target"],
      "native_identity" => native,
      "host_id" => input["host_id"],
      "elixir" => System.version(),
      "observer_environment" => observer_pin!(input["observer_environment"]),
      "otp" => "29.1.2",
      "tools" => tools,
      "python_environment" => %{
        "root" => Path.expand(input["python_environment"]),
        "inventory" => Manifest.complete_tree!(input["python_environment"])
      },
      "rust_observer" => Manifest.commitment!(Path.expand(input["rust_observer"]))
    }

    Manifest.write!(output, record)
    record
  end

  def create(path, output) do
    input = Manifest.json!(path) |> Manifest.exact!(@keys)
    "snakebridge.ffi.freeze-inputs/1" = input["schema"]
    # The protocol is source owned. A user-supplied file may route a copied
    # protocol but cannot reduce denominators, stages or host obligations.
    protocol = Manifest.json!(Path.expand("../../qualification/ffi/protocol.json", __DIR__))
    true = Manifest.json!(input["protocol"]) == protocol
    true = Enum.sort(Map.keys(input["source_roots"])) == ~w(snakebridge snakepit sub)
    roots = Map.new(input["source_roots"], fn {name, root} -> {name, Path.expand(root)} end)
    output_root = Path.expand("integration/contracts/qualification/results", roots["snakebridge"])

    unless String.starts_with?(Path.expand(output), output_root <> "/"),
      do: Manifest.outside!(output, Map.values(roots))

    toolchains = toolchains!(input["toolchains"])
    packages = Manifest.commitment!(Path.expand(input["package_artifacts"]))
    results = Manifest.commitment!(Path.expand(input["package_results"]))
    _ = SnakeBridge.Qualification.PackageInputs.verify!(packages["path"], results["path"])
    oracles = Manifest.json!(input["oracle_inventory"])

    true =
      oracles["schema"] == "snakebridge.ffi.oracle-inventory/1" and
        oracles["status"] == "executed_passed"

    for language <- ~w(python rust) do
      families = Map.fetch!(input["development_families"], language)

      passed =
        for family <- oracles["families"],
            family["language"] == language and family["status"] == "executed_passed",
            do: family["upstream_family"]

      true =
        length(families) >= 12 and Enum.uniq(families) == families and
          Enum.all?(families, &Manifest.id?/1)

      true = Enum.sort(families) == Enum.sort(passed) and Enum.uniq(passed) == passed
    end

    true = is_list(input["lockfiles"]) and length(input["lockfiles"]) in 1..128
    true = is_list(input["exposed_rounds"]) and length(input["exposed_rounds"]) <= 1024

    for receipt <- input["exposed_rounds"] do
      Manifest.exact!(receipt, ~w(path sha256))
      Manifest.verify!(receipt)
      exposure = Manifest.json!(receipt["path"])
      true = exposure["schema"] == "snakebridge.ffi.exposure/1" and is_list(exposure["families"])
      true = Enum.all?(exposure["families"], &Manifest.id?/1)
    end

    record = %{
      "schema" => "snakebridge.ffi.freeze/1",
      "protocol" => Manifest.commitment!(Path.expand(input["protocol"])),
      "policy" => Manifest.commitment!(Path.expand(input["policy"])),
      "source_roots" => roots,
      "sources" => Map.new(roots, fn {name, root} -> {name, Manifest.tree!(root)} end),
      "package_artifacts" => packages,
      "package_results" => results,
      "locks" => Enum.map(input["lockfiles"], &Manifest.commitment!(Path.expand(&1))),
      "toolchains" => toolchains,
      "oracle_inventory" => Manifest.commitment!(Path.expand(input["oracle_inventory"])),
      "development_families" => input["development_families"],
      "exposed_rounds" => input["exposed_rounds"]
    }

    record = Map.put(record, "frozen_id", identity(record))
    verify!(record)
    Manifest.write!(output, record)
    record
  end

  # Routing is host-local data. The identity includes every frozen byte/semantic
  # name while excluding physical paths for rebased copies and tool installations.
  def identity(record) do
    record
    |> Map.drop(["frozen_id", "source_roots"])
    |> Map.update!("toolchains", fn hosts ->
      Map.new(hosts, fn {host, receipt} ->
        receipt =
          Map.update!(receipt, "tools", fn tools ->
            Map.new(tools, fn {name, tool} -> {name, Map.delete(tool, "executable")} end)
          end)

        receipt =
          Map.update!(receipt, "native_identity", fn identity ->
            identity
            |> Map.update!("probe", &Map.drop(&1, ~w(argv elapsed_ms original_os_pid)))
            |> Map.update!("observation", &Map.delete(&1, "process_id"))
          end)

        receipt =
          Map.update!(receipt, "observer_environment", &Map.drop(&1, ["root", "executable"]))

        {host,
         receipt
         |> Map.update!("rust_observer", &Map.delete(&1, "path"))
         |> Map.update!("python_environment", &Map.delete(&1, "root"))}
      end)
    end)
    |> then(fn value ->
      Enum.reduce(
        ~w(protocol policy package_artifacts package_results oracle_inventory),
        value,
        fn key, acc -> Map.update!(acc, key, &Map.delete(&1, "path")) end
      )
    end)
    |> Map.update!("locks", fn locks -> Enum.map(locks, &Map.delete(&1, "path")) end)
    |> Map.update!("exposed_rounds", fn receipts ->
      Enum.map(receipts, &Map.delete(&1, "path"))
    end)
    |> Manifest.canonical()
    |> Manifest.hash()
  end

  def bind(record, host) do
    true = host["target"] == Manifest.target!()
    roots = host["source_roots"] || record["source_roots"]
    true = Enum.sort(Map.keys(roots)) == ~w(snakebridge snakepit sub)
    routes = host["frozen_inputs"] || %{}

    true =
      Map.keys(routes) --
        ~w(protocol policy package_artifacts package_results oracle_inventory locks exposed_rounds) ==
        []

    result =
      Enum.reduce(
        ~w(protocol policy package_artifacts package_results oracle_inventory),
        %{record | "source_roots" => roots},
        fn key, acc ->
          if routes[key], do: put_in(acc, [key, "path"], Path.expand(routes[key])), else: acc
        end
      )

    result =
      if routes["locks"] do
        true = length(routes["locks"]) == length(record["locks"])

        Map.put(
          result,
          "locks",
          Enum.zip_with(record["locks"], routes["locks"], &Map.put(&1, "path", Path.expand(&2)))
        )
      else
        result
      end

    result =
      if routes["exposed_rounds"] do
        true = length(routes["exposed_rounds"]) == length(record["exposed_rounds"])

        Map.put(
          result,
          "exposed_rounds",
          Enum.zip_with(
            record["exposed_rounds"],
            routes["exposed_rounds"],
            &Map.put(&1, "path", Path.expand(&2))
          )
        )
      else
        result
      end

    true = identity(result) == record["frozen_id"]
    result
  end

  def verify!(record) do
    true =
      record["schema"] == "snakebridge.ffi.freeze/1" and identity(record) == record["frozen_id"]

    for {name, root} <- record["source_roots"],
        do: Manifest.verify_tree!(root, record["sources"][name])

    for key <- ~w(protocol policy package_artifacts package_results oracle_inventory),
        do: Manifest.verify!(record[key])

    for lock <- record["locks"], do: Manifest.verify!(lock)
    for exposed <- record["exposed_rounds"], do: Manifest.verify!(exposed)

    _ =
      SnakeBridge.Qualification.PackageInputs.verify!(
        record["package_artifacts"]["path"],
        record["package_results"]["path"]
      )

    :ok
  end

  def verify_host!(record, host) do
    runtime!()
    frozen = record["toolchains"][Manifest.host!()]
    true = frozen["target"] == Manifest.target!() and frozen["host_id"] == host["host_id"]
    :ok = Manifest.verify_native_identity!(frozen["native_identity"])

    for name <- @tools do
      path = Map.fetch!(host, name)
      true = Manifest.hash(Manifest.bytes!(path, 536_870_912)) == frozen["tools"][name]["sha256"]
    end

    true =
      Manifest.hash(Manifest.bytes!(host["rust_observer"], 536_870_912)) ==
        frozen["rust_observer"]["sha256"]

    true = observer_pin!(frozen["observer_environment"]["root"]) == frozen["observer_environment"]

    Manifest.verify_complete_tree!(
      host["python_environment"],
      frozen["python_environment"]["inventory"]
    )

    :ok
  end

  defp observer_pin!(root) do
    executable = SnakeBridge.Observer.Linked.observer_python() |> Path.expand()
    root = Path.expand(root)
    true = String.starts_with?(executable, root <> "/")

    %{
      "root" => root,
      "executable" => executable,
      "sha256" => Manifest.hash(Manifest.bytes!(executable, 536_870_912)),
      "inventory" => Manifest.complete_tree!(root)
    }
  end

  defp toolchains!(paths) do
    true = is_list(paths) and length(paths) == 2
    records = Enum.map(paths, &Manifest.json!/1)
    true = Enum.sort(Enum.map(records, & &1["host"])) == ~w(linux windows)

    Map.new(records, fn record ->
      Manifest.exact!(
        record,
        ~w(schema state host target native_identity host_id elixir otp tools rust_observer python_environment observer_environment)
      )

      true =
        record["schema"] == "snakebridge.ffi.tools/1" and record["state"] == "executed_passed"

      true = record["elixir"] == "1.20.5" and record["otp"] == "29.1.2"
      Manifest.native_identity_valid!(record["native_identity"], record["target"])
      true = Enum.sort(Map.keys(record["tools"])) == @tools

      for {name, tool} <- record["tools"] do
        Manifest.exact!(tool, ~w(executable sha256 argv observation))
        true = Manifest.digest?(tool["sha256"])
        version!(name, tool["observation"])
      end

      true = Manifest.digest?(record["rust_observer"]["sha256"])
      {record["host"], record}
    end)
  end

  defp runtime! do
    true = System.version() == "1.20.5" and System.otp_release() == "29"

    otp =
      Path.join([to_string(:code.root_dir()), "releases", "29", "OTP_VERSION"])
      |> File.read!()
      |> String.trim()

    true = otp == "29.1.2"
  end

  defp version!("python", observation) do
    [_, minor] = Regex.run(~r/Python 3\.(\d+)\./, observation)
    true = String.to_integer(minor) >= 13
  end

  defp version!(name, observation) do
    required =
      case name do
        "cargo" -> "cargo 1.98.0"
        "rustc" -> "rustc 1.98.0"
        "elixir" -> "Elixir 1.20.5"
        "mix" -> "Mix 1.20.5"
      end

    true = String.contains?(observation, required)
  end
end
