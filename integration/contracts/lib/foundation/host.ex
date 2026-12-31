defmodule SnakeBridge.Foundation.Host do
  @moduledoc false
  alias SnakeBridge.Qualification.{Command, Manifest}
  alias SnakeBridge.Foundation.Registry
  @keys ~w(schema host_id controller_host_id target os architecture native emulated wsl seed tools repositories inputs cells watchdogs)
  @tools ~w(mix elixir python cargo rustc openssl git)
  @inputs ~w(pit_host sub_host artifact_inputs delivery_inputs packages ffi_results release diagnostics saturation experiments reflection)
  def read!(path) do
    host = Manifest.json!(path)
    Manifest.exact!(host, @keys)
    true = host["schema"] == "snakebridge.foundation.host/1"
    true = Manifest.id?(host["host_id"]) and Manifest.id?(host["controller_host_id"])
    true = host["target"] in Registry.targets() and host["os"] in ~w(linux windows)
    true = host["architecture"] in ~w(x86_64 aarch64)
    true = host["native"] == true and host["emulated"] == false and host["wsl"] == false
    true = host["target"] == Manifest.target!() and host["os"] == Manifest.host!()
    true = String.starts_with?(host["target"], host["architecture"] <> "-")
    if host["os"] == "linux" do
      kernel = File.read!("/proc/sys/kernel/osrelease")
      true = byte_size(kernel) <= 4096
      false = String.contains?(String.downcase(kernel), "microsoft")
    end
    true = is_integer(host["seed"]) and host["seed"] in 0..4_294_967_295
    Manifest.exact!(host["tools"], @tools)
    for {_, tool} <- host["tools"], tool != nil do
      Manifest.exact!(tool, ~w(path sha256 version))
      true = Path.type(tool["path"]) == :absolute and is_binary(tool["version"]) and byte_size(tool["version"]) in 1..1024
      true = Manifest.hash(Manifest.bytes!(tool["path"], 536_870_912)) == tool["sha256"]
    end
    Manifest.exact!(host["repositories"], ~w(sub snakepit snakebridge))
    for {_, repository} <- host["repositories"] do
      Manifest.exact!(repository, ~w(root head source_manifest source_sha256))
      true = Path.type(repository["root"]) == :absolute and Manifest.digest?(repository["source_sha256"])
      Manifest.verify!(repository["source_manifest"])
      actual = Manifest.tree!(repository["root"])
      true = actual == Manifest.json!(repository["source_manifest"]["path"])
      true = Manifest.hash(Manifest.canonical(actual)) == repository["source_sha256"]
      true = is_binary(repository["head"]) and Regex.match?(~r/\A[0-9a-f]{40}\z/, repository["head"])
    end
    Manifest.exact!(host["inputs"], @inputs)
    for {_, input} <- host["inputs"], input != nil do
      Manifest.exact!(input, ~w(path sha256))
      true = Path.type(input["path"]) == :absolute
      Manifest.verify!(input)
    end
    true = is_map(host["cells"]) and map_size(host["cells"]) <= 512
    allowed = Registry.required!()["coordinates"] |> Enum.map(& &1["id"])
    true = Enum.all?(Map.keys(host["cells"]), &(&1 in allowed))
    Manifest.exact!(host["watchdogs"], ~w(history_ms tool_ms))
    true = host["watchdogs"]["history_ms"] in 1..30_000 and host["watchdogs"]["tool_ms"] in 1..600_000
    host
  end
  def identity(host), do: Map.take(host, ~w(host_id controller_host_id target os architecture native emulated wsl))
  def input!(host, key) do
    case host["inputs"][key] do
      nil -> throw({:awaiting_host, "missing explicit " <> key <> " input"})
      descriptor -> Manifest.verify!(descriptor); Manifest.json!(descriptor["path"])
    end
  end
  def tool!(host, name) do
    case host["tools"][name] do
      nil -> throw({:awaiting_host, "missing actual " <> name <> " tool"})
      descriptor ->
        true = Manifest.hash(Manifest.bytes!(descriptor["path"], 536_870_912)) == descriptor["sha256"]
        descriptor["path"]
    end
  end
  def verify_history!(host) do
    executable = tool!(host, "git")
    for {_, repository} <- host["repositories"] do
      result = Command.run(executable, ["rev-parse", "HEAD"], repository["root"], 10_000)
      true = result.status == "passed" and String.trim(result.output) == repository["head"]
    end
    :ok
  end
  def verify_tools!(host, output) do
    true = System.version() == "1.20.5" and to_string(:erlang.system_info(:otp_release)) == "29"
    patch = Path.join([to_string(:code.root_dir()), "releases", "29", "OTP_VERSION"])
    true = String.trim(File.read!(patch)) == "29.1.2"
    for {name, configured} <- host["tools"], configured != nil, into: %{} do
      args = if name == "openssl", do: ["version"], else: ["--version"]
      receipt = Command.run(tool!(host, name), args, output, 30_000)
      true = receipt.status == "passed" and receipt.cleanup == "root_exit_observed"
      actual = String.trim(receipt.output)
      true = String.contains?(actual, configured["version"])
      true = case name do
        "elixir" -> String.contains?(actual, "Elixir 1.20.5")
        "mix" -> String.contains?(actual, "Mix 1.20.5")
        "python" -> Regex.match?(~r/\APython 3\.(?:1[3-9]|[2-9][0-9])\./, actual)
        "rustc" -> String.starts_with?(actual, "rustc 1.98.0 ")
        "cargo" -> String.starts_with?(actual, "cargo 1.98.0 ")
        "openssl" -> String.starts_with?(actual, "OpenSSL ")
        "git" -> String.starts_with?(actual, "git version ")
      end
      path = Path.join(output, "tool-" <> name <> ".json")
      record = receipt |> Map.delete(:output) |> Map.new(fn {key,value} -> {to_string(key),value} end)
        |> Map.put("identity", actual) |> Map.put("declared", configured["version"])
      Manifest.write!(path, record)
      {name, SnakeBridge.Foundation.Report.artifact(path, output)}
    end
  end
  def verify_sources!(host) do
    for {_, repository} <- host["repositories"] do
      true = Manifest.hash(Manifest.canonical(Manifest.tree!(repository["root"]))) == repository["source_sha256"]
    end
    :ok
  end
end
