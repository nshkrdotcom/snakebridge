defmodule SnakeBridge.Observer.Signing do
  @moduledoc "Explicit pinned native release-signing tool, before final-byte hashing."
  @keys ~w(native_scope_powershell_sha256 native_scope_sha256 native_scope_shell_sha256 policy_id powershell powershell_sha256 publisher_thumbprint release_script release_script_sha256 signtool signtool_sha256 store_location store_name timestamp_url)

  def finalize(executable, policy, language) do
    case :os.type() do
      {:win32, _} -> windows(executable, policy, language)
      {:unix, :linux} ->
        if policy != nil, do: raise(ArgumentError, "Windows signature policy on a Linux build")
        :ok
      _ -> raise ArgumentError, "unsupported native release host"
    end
  end

  def verify(executable, policy, language) do
    case :os.type() do
      {:win32, _} -> windows(executable, policy, language, true)
      {:unix, :linux} ->
        if policy != nil, do: raise(ArgumentError, "Windows signature policy on a Linux build")
        :ok
      _ -> raise ArgumentError, "unsupported native release host"
    end
  end

  defp windows(executable, document, language, verify_only \\ false) do
    profile = policy!(document, language)
    scripts = Path.dirname(profile["release_script"])
    sources = [{Path.expand("../build_support/native_scope.py", scripts), profile["native_scope_sha256"]},
      {Path.expand("../build_support/native_scope_shell.py", scripts), profile["native_scope_shell_sha256"]},
      {Path.join(scripts, "native-scope.ps1"), profile["native_scope_powershell_sha256"]}]
    native_python = SnakeBridge.Observer.Command.native_tools!()["python"]
    evidence = SnakeBridge.Observer.Command.directory!("signing")
    for {path, digest} <- [{profile["powershell"], profile["powershell_sha256"]},
        {profile["signtool"], profile["signtool_sha256"]},
        {profile["release_script"], profile["release_script_sha256"]} | sources] do
      true = digest == fingerprint!(path)
    end
    args = ["-NoProfile", "-NonInteractive", "-File", profile["release_script"],
      "-Path", executable, "-Target", SnakeBridge.Observer.NativeTarget.target!(profile["powershell"], profile["powershell_sha256"]), "-SignTool", profile["signtool"],
      "-Thumbprint", profile["publisher_thumbprint"], "-PolicyId", profile["policy_id"],
      "-NativePython", native_python["path"], "-NativePythonSha256", native_python["sha256"],
      "-NativeScopeSha256", profile["native_scope_sha256"], "-NativeScopeShellSha256", profile["native_scope_shell_sha256"],
      "-NativeScopePowerShellSha256", profile["native_scope_powershell_sha256"], "-NativeEvidence", evidence]
    args = if verify_only or language == "python", do: args ++ ["-VerifyOnly"], else: args ++ [
      "-StoreLocation", profile["store_location"], "-StoreName", profile["store_name"],
      "-TimestampUrl", profile["timestamp_url"]]
    # This is the canonical Sub public-release tool as a pinned author-time
    # artifact. No Sub application/module or sibling source is loaded here.
    output = SnakeBridge.Observer.Command.capture!(profile["powershell"], args,
      timeout: 600_000, max_output: 1_048_576, expected_sha256: profile["powershell_sha256"]).output
    for {path, digest} <- [{profile["powershell"], profile["powershell_sha256"]},
        {profile["signtool"], profile["signtool_sha256"]},
        {profile["release_script"], profile["release_script_sha256"]} | sources] do
      true = digest == fingerprint!(path)
    end
    receipt = output |> String.split("\n", trim: true) |> List.last() |> JSON.decode!()
    validate_receipt!(receipt, executable, profile, SnakeBridge.Observer.NativeTarget.target!(profile["powershell"], profile["powershell_sha256"]))
    {:ok, receipt}
  end

  @doc false
  def validate_receipt!(receipt, executable, profile, target) do
    true = is_map(receipt) and Enum.sort(Map.keys(receipt)) == ~w(artifacts policy_id publisher_thumbprint schema target timestamp_required trust)
    true = receipt["schema"] == "sub.signature-receipt/1" and receipt["trust"] == "release"
    true = receipt["target"] == target and receipt["policy_id"] == profile["policy_id"]
    true = receipt["publisher_thumbprint"] == profile["publisher_thumbprint"] and receipt["timestamp_required"] == true
    [artifact] = receipt["artifacts"]
    true = Enum.sort(Map.keys(artifact)) == ~w(embedded_signatures path sha256 size)
    true = Path.expand(artifact["path"]) == Path.expand(executable)
    true = artifact["embedded_signatures"] in 1..128
    true = artifact["sha256"] == fingerprint!(executable) and artifact["size"] == File.stat!(executable).size
    :ok
  end

  @doc false
  def policy!(document, language) do
    unless is_map(document) and Enum.sort(Map.keys(document)) == ~w(profiles schema) and
      document["schema"] == "snakebridge.windows-signing/1" and is_map(document["profiles"]) and
      Enum.sort(Map.keys(document["profiles"])) == ~w(python rust) and language in ~w(python rust),
      do: raise(ArgumentError, "explicit Python and Rust release-signing profiles required")
    # Both named profiles belong to this one closed document. An unused legacy
    # shape must not pass parsing before another language later selects it.
    Enum.each(Map.values(document["profiles"]), &profile!/1)
    document["profiles"][language]
  end

  defp profile!(profile) do
    unless is_map(profile) and Enum.sort(Map.keys(profile)) == @keys and
      Enum.all?(~w(powershell signtool release_script), &(absolute?(profile[&1]))) and
      Enum.all?(~w(powershell_sha256 signtool_sha256 release_script_sha256 native_scope_sha256 native_scope_shell_sha256 native_scope_powershell_sha256), &(digest?(profile[&1]))) and
      is_binary(profile["publisher_thumbprint"]) and Regex.match?(~r/\A[0-9A-F]{40}\z/, profile["publisher_thumbprint"]) and
      is_binary(profile["policy_id"]) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.+-]{0,63}\z/, profile["policy_id"]) and
      profile["store_location"] in ~w(CurrentUser LocalMachine) and is_binary(profile["store_name"]) and
      Regex.match?(~r/\A[A-Za-z0-9_-]{1,64}\z/, profile["store_name"]) and
      https?(profile["timestamp_url"]),
      do: raise(ArgumentError, "invalid pinned native release-signing policy")
    profile
  end
  defp https?(value) when is_binary(value) and byte_size(value) <= 4096 do
    case URI.parse(value) do
      %URI{scheme: "https", host: host, userinfo: nil, fragment: nil} when is_binary(host) and host != "" -> true
      _ -> false
    end
  end
  defp https?(_), do: false
  defp absolute?(value), do: is_binary(value) and byte_size(value) in 1..4096 and Path.type(value) == :absolute and
    not String.contains?(value, <<0>>) and Enum.all?(Path.split(value), &(&1 not in [".", ".."]))
  defp digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)
  defp fingerprint!(path) do
    true = absolute?(path)
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size in 1..536_870_912
    File.open!(path, [:read, :binary], fn io -> hash(io, :crypto.hash_init(:sha256), size) end)
  end
  defp hash(io, context, remaining) do
    case IO.binread(io, 65_536) do
      :eof when remaining == 0 -> :crypto.hash_final(context) |> Base.encode16(case: :lower)
      bytes when is_binary(bytes) and byte_size(bytes) <= remaining -> hash(io, :crypto.hash_update(context, bytes), remaining-byte_size(bytes))
      _ -> raise ArgumentError, "release-signing tool changed during verification"
    end
  end
end
