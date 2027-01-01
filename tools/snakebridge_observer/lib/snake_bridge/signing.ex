defmodule SnakeBridge.Observer.Signing do
  @moduledoc "Explicit pinned native release-signing tool, before final-byte hashing."
  @keys ~w(policy_id powershell powershell_sha256 publisher_thumbprint release_script release_script_sha256 signtool signtool_sha256 store_location store_name timestamp_url)
  @maximum_output 1_048_576

  def finalize(executable, policy, language), do: check(executable, policy, language, false)
  def verify(executable, policy, language), do: check(executable, policy, language, true)

  defp check(executable, policy, language, verify_only) do
    case :os.type() do
      {:win32, _} ->
        windows(executable, policy, language, verify_only)

      {:unix, :linux} ->
        if policy != nil, do: raise(ArgumentError, "Windows signature policy on a Linux build")
        :ok

      _ ->
        raise ArgumentError, "unsupported native release host"
    end
  end

  # Only checkout fixtures supply this atom. A JSON policy cannot select it,
  # and release verification always requires a complete release profile.
  defp windows(executable, :development, language, false) do
    "required" = System.fetch_env!("SUB_DEV_SIGNING")

    powershell =
      Path.join(System.fetch_env!("SystemRoot"), "System32/WindowsPowerShell/v1.0/powershell.exe")

    digest = fingerprint!(executable)

    args =
      case language do
        "rust" ->
          ["-File", System.fetch_env!("SUB_DEV_SIGN_SCRIPT"), "-VerifyOnly", "-Path", executable]

        "python" ->
          [
            "-Command",
            """
            $ErrorActionPreference='Stop'
            $path=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('#{Base.encode64(executable)}'))
            $s=Get-AuthenticodeSignature -LiteralPath $path
            if ($s.SignatureType -ne 'Authenticode' -or $s.Status -ne 'Valid' -or
                !$s.TimeStamperCertificate -or
                $s.SignerCertificate.GetNameInfo('SimpleName',$false) -cne 'Python Software Foundation') {
              throw 'Use a signed Python Software Foundation interpreter'
            }
            """
          ]
      end

    run!(powershell, ["-NoProfile", "-NonInteractive" | args], 30_000)
    ^digest = fingerprint!(executable)
    :ok
  end

  defp windows(executable, document, language, verify_only) do
    profile = policy!(document, language)

    for {path, digest} <- [
          {profile["powershell"], profile["powershell_sha256"]},
          {profile["signtool"], profile["signtool_sha256"]},
          {profile["release_script"], profile["release_script_sha256"]}
        ] do
      true = digest == fingerprint!(path)
    end

    target = native_target!(profile)

    args = [
      "-NoProfile",
      "-NonInteractive",
      "-File",
      profile["release_script"],
      "-Path",
      executable,
      "-Target",
      target,
      "-SignTool",
      profile["signtool"],
      "-Thumbprint",
      profile["publisher_thumbprint"],
      "-PolicyId",
      profile["policy_id"]
    ]

    args =
      if verify_only or language == "python",
        do: args ++ ["-VerifyOnly"],
        else:
          args ++
            [
              "-StoreLocation",
              profile["store_location"],
              "-StoreName",
              profile["store_name"],
              "-TimestampUrl",
              profile["timestamp_url"]
            ]

    # This is the canonical Sub public-release tool as a pinned author-time
    # artifact. No Sub application/module or sibling source is loaded here.
    output = run!(profile["powershell"], args)

    for {path, digest} <- [
          {profile["powershell"], profile["powershell_sha256"]},
          {profile["signtool"], profile["signtool_sha256"]},
          {profile["release_script"], profile["release_script_sha256"]}
        ] do
      true = digest == fingerprint!(path)
    end

    receipt = output |> String.split("\n", trim: true) |> List.last() |> JSON.decode!()
    validate_receipt!(receipt, executable, profile, target)
    {:ok, receipt}
  end

  @doc false
  def validate_receipt!(receipt, executable, profile, target) do
    true =
      is_map(receipt) and
        Enum.sort(Map.keys(receipt)) ==
          ~w(artifacts policy_id publisher_thumbprint schema target timestamp_required trust)

    true = receipt["schema"] == "sub.signature-receipt/1" and receipt["trust"] == "release"
    true = receipt["target"] == target and receipt["policy_id"] == profile["policy_id"]

    true =
      receipt["publisher_thumbprint"] == profile["publisher_thumbprint"] and
        receipt["timestamp_required"] == true

    [artifact] = receipt["artifacts"]
    true = Enum.sort(Map.keys(artifact)) == ~w(embedded_signatures path sha256 size)
    true = Path.expand(artifact["path"]) == Path.expand(executable)
    true = artifact["embedded_signatures"] in 1..128

    true =
      artifact["sha256"] == fingerprint!(executable) and
        artifact["size"] == File.stat!(executable).size

    :ok
  end

  @doc false
  def policy!(document, language) do
    unless is_map(document) and Enum.sort(Map.keys(document)) == ~w(profiles schema) and
             document["schema"] == "snakebridge.windows-signing/1" and
             is_map(document["profiles"]) and
             Enum.sort(Map.keys(document["profiles"])) == ~w(python rust) and
             language in ~w(python rust),
           do: raise(ArgumentError, "explicit Python and Rust release-signing profiles required")

    profile = document["profiles"][language]

    unless is_map(profile) and Enum.sort(Map.keys(profile)) == @keys and
             Enum.all?(~w(powershell signtool release_script), &absolute?(profile[&1])) and
             Enum.all?(
               ~w(powershell_sha256 signtool_sha256 release_script_sha256),
               &digest?(profile[&1])
             ) and
             is_binary(profile["publisher_thumbprint"]) and
             Regex.match?(~r/\A[0-9A-F]{40}\z/, profile["publisher_thumbprint"]) and
             is_binary(profile["policy_id"]) and
             Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.+-]{0,63}\z/, profile["policy_id"]) and
             profile["store_location"] in ~w(CurrentUser LocalMachine) and
             is_binary(profile["store_name"]) and
             Regex.match?(~r/\A[A-Za-z0-9_-]{1,64}\z/, profile["store_name"]) and
             https?(profile["timestamp_url"]),
           do: raise(ArgumentError, "invalid pinned native release-signing policy")

    profile
  end

  defp https?(value) when is_binary(value) and byte_size(value) <= 4096 do
    case URI.parse(value) do
      %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}
      when is_binary(host) and host != "" ->
        true

      _ ->
        false
    end
  end

  defp https?(_), do: false

  defp absolute?(value),
    do:
      is_binary(value) and byte_size(value) in 1..4096 and Path.type(value) == :absolute and
        not String.contains?(value, <<0>>) and
        Enum.all?(Path.split(value), &(&1 not in [".", ".."]))

  defp digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp native_target!(profile) do
    true = :erlang.system_info(:wordsize) == 8
    # Query the actual BEAM process through IsWow64Process2. Inherited
    # PROCESSOR_ARCHITECTURE/W6432 strings cannot grant native-target status.
    script =
      Path.join(to_string(:code.priv_dir(:snakebridge_observer)), "windows/native-host.ps1")
      |> Path.expand()

    source_pin = fingerprint!(script)
    original_pid = :os.getpid() |> to_string() |> String.to_integer()

    observed =
      run!(
        profile["powershell"],
        [
          "-NoProfile",
          "-NonInteractive",
          "-File",
          script,
          "-TargetProcessId",
          Integer.to_string(original_pid)
        ],
        10_000
      )
      |> String.trim()
      |> JSON.decode!()

    true = source_pin == fingerprint!(script)

    true =
      Enum.sort(Map.keys(observed)) ==
        ~w(architecture emulated native_machine process_id process_machine schema)

    true =
      observed["schema"] == "snakebridge.native-machine/1" and
        observed["process_id"] == original_pid

    true = observed["process_machine"] == 0 and observed["emulated"] == false

    case {observed["architecture"], observed["native_machine"]} do
      {"x86_64", 0x8664} -> "x86_64-pc-windows-msvc"
      {"aarch64", 0xAA64} -> "aarch64-pc-windows-msvc"
      _ -> raise ArgumentError, "unsupported native Windows release target"
    end
  end

  defp fingerprint!(path) do
    true = absolute?(path)
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size in 1..536_870_912
    File.open!(path, [:read, :binary], fn io -> hash(io, :crypto.hash_init(:sha256), size) end)
  end

  defp hash(io, context, remaining) do
    case IO.binread(io, 65_536) do
      :eof when remaining == 0 ->
        :crypto.hash_final(context) |> Base.encode16(case: :lower)

      bytes when is_binary(bytes) and byte_size(bytes) <= remaining ->
        hash(io, :crypto.hash_update(context, bytes), remaining - byte_size(bytes))

      _ ->
        raise ArgumentError, "release-signing tool changed during verification"
    end
  end

  defp run!(executable, args, timeout_ms \\ 600_000) do
    ending = System.monotonic_time(:millisecond) + timeout_ms

    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        :use_stdio,
        :stderr_to_stdout,
        :hide,
        {:args, args}
      ])

    {:os_pid, original_pid} = Port.info(port, :os_pid)

    try do
      wait!(port, ending, 0, [], original_pid)
    after
      if Port.info(port), do: Port.close(port)
    end
  end

  defp wait!(port, ending, size, parts, original_pid) do
    receive do
      {^port, {:data, bytes}} when size + byte_size(bytes) <= @maximum_output ->
        wait!(port, ending, size + byte_size(bytes), [bytes | parts], original_pid)

      {^port, {:exit_status, 0}} ->
        parts |> Enum.reverse() |> IO.iodata_to_binary()

      {^port, {:exit_status, _}} ->
        raise ArgumentError, "native signature policy rejected artifact"

      {^port, {:data, _}} ->
        raise ArgumentError, "release-signing output limit; unresolved tool PID #{original_pid}"
    after
      max(0, ending - System.monotonic_time(:millisecond)) ->
        raise ArgumentError, "release-signing deadline; unresolved tool PID #{original_pid}"
    end
  end
end
