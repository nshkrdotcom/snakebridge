defmodule SnakeBridge.Qualification.Freeze do
  @moduledoc false
  alias SnakeBridge.Qualification.{Manifest, Command}
  @keys ~w(schema source_roots policy protocol package_artifacts package_results lockfiles toolchains oracle_inventory development_families exposed_rounds)
  @tools ~w(cargo elixir mix observer_python python rustc rustdoc)

  def capture_tools(path, output) do
    Command.audit_root!(Path.join(Path.dirname(Path.expand(output)), "tool-commands"))
    input = Manifest.json!(path) |> Manifest.exact!(~w(schema host_id tools rust_observer python_environment observer_environment))
    "snakebridge.ffi.tools-inputs/1" = input["schema"]
    runtime!()
    true = Manifest.id?(input["host_id"]) and Enum.sort(Map.keys(input["tools"])) == @tools
    tools = Map.new(input["tools"], fn {name, configured} ->
      Manifest.exact!(configured, ~w(executable args))
      true = configured["args"] == ["--version"]
      executable = System.find_executable(configured["executable"]) || raise "required native tool unavailable"
      executable = Path.expand(executable)
      image = if name in ~w(python observer_python), do: SnakeBridge.Observer.PythonImage.capture!(executable)
      {program, environment} = if image,
        do: SnakeBridge.Observer.PythonImage.launch!(executable, image, []), else: {executable, []}
      result = Command.run(program, configured["args"], File.cwd!(), 10_000, 65_536, environment)
      true = result.status == "passed"
      version!(name, result.output)
      tool = %{"executable" => executable, "sha256" => Manifest.file_hash!(executable),
        "argv" => configured["args"], "observation" => result.output}
      if image, do: SnakeBridge.Observer.PythonImage.verify!(executable, image)
      {name, if(image, do: Map.put(tool, "image", image), else: tool)}
    end)
    observer = SnakeBridge.Observer.AuthoringEnvironment.capture!(Path.expand(input["observer_environment"]),
      tools["observer_python"]["executable"])
    Manifest.outside!(observer["root"], [Path.expand(input["python_environment"])])
    Manifest.outside!(Path.expand(input["python_environment"]), [observer["root"]])
    observer = %{"root" => observer["root"], "inventory" => observer["inventory"],
      "sha256" => SnakeBridge.Observer.AuthoringEnvironment.identity(observer)}
    record = %{"schema" => "snakebridge.ffi.tools/1", "state" => "executed_passed", "host" => Manifest.host!(),
      "target" => Manifest.target!(), "host_id" => input["host_id"], "elixir" => System.version(),
      "otp" => "29.1.2", "tools" => tools, "observer_environment" => observer, "python_environment" => %{
        "root" => Path.expand(input["python_environment"]), "inventory" => Manifest.complete_tree!(input["python_environment"])}, "rust_observer" => Manifest.commitment!(Path.expand(input["rust_observer"]))}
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
    unless String.starts_with?(Path.expand(output), output_root <> "/"), do: Manifest.outside!(output, Map.values(roots))
    toolchains = toolchains!(input["toolchains"])
    packages = Manifest.commitment!(Path.expand(input["package_artifacts"]))
    results = Manifest.commitment!(Path.expand(input["package_results"]))
    _ = SnakeBridge.Qualification.PackageInputs.verify!(packages["path"], results["path"])
    oracles = Manifest.json!(input["oracle_inventory"])
    true = oracles["schema"] == "snakebridge.ffi.oracle-inventory/1" and oracles["status"] == "executed_passed"
    for language <- ~w(python rust) do
      families = Map.fetch!(input["development_families"], language)
      passed = for family <- oracles["families"], family["language"] == language and family["status"] == "executed_passed", do: family["upstream_family"]
      true = length(families) >= 12 and Enum.uniq(families) == families and Enum.all?(families, &Manifest.id?/1)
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
    record = %{"schema" => "snakebridge.ffi.freeze/1", "protocol" => Manifest.commitment!(Path.expand(input["protocol"])),
      "policy" => Manifest.commitment!(Path.expand(input["policy"])), "source_roots" => roots,
      "sources" => Map.new(roots, fn {name, root} -> {name, Manifest.tree!(root)} end),
      "package_artifacts" => packages, "package_results" => results,
      "locks" => Enum.map(input["lockfiles"], &(Manifest.commitment!(Path.expand(&1)))), "toolchains" => toolchains,
      "oracle_inventory" => Manifest.commitment!(Path.expand(input["oracle_inventory"])),
      "development_families" => input["development_families"], "exposed_rounds" => input["exposed_rounds"]}
    record = Map.put(record, "frozen_id", identity(record))
    verify!(record)
    Manifest.write!(output, record)
    record
  end

  # Routing is host-local data. The identity includes every frozen byte/semantic
  # name while excluding physical paths for rebased copies and tool installations.
  def identity(record) do
    record |> Map.drop(["frozen_id", "source_roots"])
    |> Map.update!("toolchains", fn hosts -> Map.new(hosts, fn {host, receipt} ->
      receipt = Map.update!(receipt, "tools", fn tools -> Map.new(tools, fn {name, tool} ->
        tool = Map.delete(tool, "executable")
        {name, if(tool["image"], do: Map.update!(tool, "image", &SnakeBridge.Observer.PythonImage.identity/1), else: tool)}
      end) end)
      {host, receipt |> Map.update!("rust_observer", &Map.delete(&1, "path")) |> Map.update!("python_environment", &Map.delete(&1, "root"))
        |> Map.update!("observer_environment", &Map.delete(&1, "root"))}
    end) end)
    |> then(fn value -> Enum.reduce(~w(protocol policy package_artifacts package_results oracle_inventory), value,
      fn key, acc -> Map.update!(acc, key, &Map.delete(&1, "path")) end) end)
    |> Map.update!("locks", fn locks -> Enum.map(locks, &Map.delete(&1, "path")) end)
    |> Map.update!("exposed_rounds", fn receipts -> Enum.map(receipts, &Map.delete(&1, "path")) end)
    |> Manifest.canonical() |> Manifest.hash()
  end

  def bind(record, host) do
    true = host["target"] == Manifest.target!()
    roots = host["source_roots"] || record["source_roots"]
    true = Enum.sort(Map.keys(roots)) == ~w(snakebridge snakepit sub)
    routes = host["frozen_inputs"] || %{}
    true = Map.keys(routes) -- ~w(protocol policy package_artifacts package_results oracle_inventory locks exposed_rounds) == []
    result = Enum.reduce(~w(protocol policy package_artifacts package_results oracle_inventory), %{record | "source_roots" => roots}, fn key, acc ->
      if routes[key], do: put_in(acc, [key, "path"], Path.expand(routes[key])), else: acc
    end)
    result = if routes["locks"] do
      true = length(routes["locks"]) == length(record["locks"])
      Map.put(result, "locks", Enum.zip_with(record["locks"], routes["locks"], &Map.put(&1, "path", Path.expand(&2))))
    else result end
    result = if routes["exposed_rounds"] do
      true = length(routes["exposed_rounds"]) == length(record["exposed_rounds"])
      Map.put(result, "exposed_rounds", Enum.zip_with(record["exposed_rounds"], routes["exposed_rounds"], &Map.put(&1, "path", Path.expand(&2))))
    else result end
    true = identity(result) == record["frozen_id"]
    result
  end

  def verify!(record) do
    true = record["schema"] == "snakebridge.ffi.freeze/1" and identity(record) == record["frozen_id"]
    for {name, root} <- record["source_roots"], do: Manifest.verify_tree!(root, record["sources"][name])
    for key <- ~w(protocol policy package_artifacts package_results oracle_inventory), do: Manifest.verify!(record[key])
    for lock <- record["locks"], do: Manifest.verify!(lock)
    for exposed <- record["exposed_rounds"], do: Manifest.verify!(exposed)
    _ = SnakeBridge.Qualification.PackageInputs.verify!(record["package_artifacts"]["path"], record["package_results"]["path"])
    :ok
  end

  def verify_host!(record, host) do
    runtime!()
    frozen = record["toolchains"][Manifest.host!()]
    true = frozen["target"] == Manifest.target!() and frozen["host_id"] == host["host_id"]
    for name <- @tools do
      path = Map.fetch!(host, name)
      true = Manifest.hash(Manifest.bytes!(path, 536_870_912)) == frozen["tools"][name]["sha256"]
      if name in ~w(python observer_python) do
        actual = SnakeBridge.Observer.PythonImage.capture!(path)
        true = SnakeBridge.Observer.PythonImage.identity(actual) ==
          SnakeBridge.Observer.PythonImage.identity(frozen["tools"][name]["image"])
      end
    end
    true = Manifest.hash(Manifest.bytes!(host["rust_observer"], 536_870_912)) == frozen["rust_observer"]["sha256"]
    Manifest.verify_complete_tree!(host["python_environment"], frozen["python_environment"]["inventory"])
    authoring = SnakeBridge.Observer.AuthoringEnvironment.verify!(host["observer_environment"],
      host["observer_python"], frozen["observer_environment"]["sha256"])
    true = authoring["inventory"] == frozen["observer_environment"]["inventory"]
    Manifest.outside!(host["observer_environment"], [host["python_environment"]])
    Manifest.outside!(host["python_environment"], [host["observer_environment"]])
    :ok
  end

  defp toolchains!(paths) do
    true = is_list(paths) and length(paths) == 2
    records = Enum.map(paths, &Manifest.json!/1)
    true = Enum.sort(Enum.map(records, & &1["host"])) == ~w(linux windows)
    Map.new(records, fn record ->
      Manifest.exact!(record, ~w(schema state host target host_id elixir otp tools rust_observer python_environment observer_environment))
      true = record["schema"] == "snakebridge.ffi.tools/1" and record["state"] == "executed_passed"
      true = record["elixir"] == "1.20.5" and record["otp"] == "29.1.2"
      true = Enum.sort(Map.keys(record["tools"])) == @tools
      for {name, tool} <- record["tools"] do
        fields = if name in ~w(python observer_python), do: ~w(executable sha256 argv observation image), else: ~w(executable sha256 argv observation)
        Manifest.exact!(tool, fields)
        true = Manifest.digest?(tool["sha256"])
        true = tool["argv"] == ["--version"] and (String.starts_with?(tool["executable"], "/") or Regex.match?(~r/\A[A-Za-z]:[\\\/]/, tool["executable"]))
        if name in ~w(python observer_python), do: SnakeBridge.Observer.PythonImage.validate!(tool["image"])
        true = is_binary(tool["observation"]) and byte_size(tool["observation"]) in 1..65_536
        version!(name, tool["observation"])
      end
      true = Manifest.digest?(record["rust_observer"]["sha256"])
      Manifest.exact!(record["observer_environment"], ~w(root inventory sha256))
      true = Manifest.digest?(record["observer_environment"]["sha256"])
      expected = %{"executable" => %{"sha256" => record["tools"]["observer_python"]["sha256"]},
        "inventory" => record["observer_environment"]["inventory"]}
      true = SnakeBridge.Observer.AuthoringEnvironment.identity(expected) == record["observer_environment"]["sha256"]
      {record["host"], record}
    end)
  end

  defp runtime! do
    true = System.version() == "1.20.5" and System.otp_release() == "29"
    otp = Path.join([to_string(:code.root_dir()), "releases", "29", "OTP_VERSION"]) |> File.read!() |> String.trim()
    true = otp == "29.1.2"
  end
  defp version!(name, observation) when name in ~w(python observer_python) do
    [_, minor] = Regex.run(~r/Python 3\.(\d+)\./, observation)
    true = String.to_integer(minor) >= 13
  end
  defp version!(name, observation) do
    required = case name do "cargo" -> "cargo 1.98.0"; "rustc" -> "rustc 1.98.0"; "rustdoc" -> "rustdoc 1.98.0"; "elixir" -> "Elixir 1.20.5"; "mix" -> "Mix 1.20.5" end
    true = String.contains?(observation, required)
  end
end
