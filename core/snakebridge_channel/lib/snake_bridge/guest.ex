defmodule SnakeBridge.Guest do
  @moduledoc """
  Construct a Python launch profile without starting a process or installing an
  environment. Snakepit's language-neutral lifecycle component consumes command,
  arguments and environment. External managers can run the same command.

  TLS is the default. Insecure loopback is a named local-test choice enforced
  again by the Python channel; remote plaintext is never inferred from a URL.
  """

  def profile(opts) when is_list(opts) do
    if valid_options?(opts), do: profile_validated(opts), else: {:error, :invalid_guest_profile}
  end
  def profile(_), do: {:error, :invalid_guest_profile}

  defp profile_validated(opts) do
    resolution = Keyword.get(opts, :resolution)
    resolved = case resolution do
      %SnakeBridge.Env.Resolution{} = value -> {:ok, value}
      nil -> SnakeBridge.Env.existing(Keyword.get(opts, :python), [])
      _ -> {:error, :invalid_environment_resolution}
    end
    worker = Keyword.get(opts, :worker_id)
    listen = Keyword.get(opts, :listen)
    token_file = Keyword.get(opts, :token_file)

    with {:ok, resolution} <- resolved,
         true <- SnakeBridge.Env.valid_resolution?(resolution),
         true <- is_binary(worker) and byte_size(worker) in 1..256 and is_binary(listen) and is_binary(token_file),
         {:ok, security} <- security(opts),
         args = ["--listen", listen, "--worker-id", worker, "--token-file", token_file] ++ security ++ flags(opts),
         {:ok, command_args} <- launch_args(Keyword.get(opts, :distribution, :bundled), Keyword.get(opts, :module_roots, []), args) do
      {:ok, [command: resolution.executable, args: command_args, env: resolution.environment]}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_guest_profile}
    end
  end

  defp launch_args(:installed, [], args), do: {:ok, ["-I", "-m", "snakebridge_channel", "--installed" | args]}
  defp launch_args(:bundled, roots, args) do
    with {:ok, runtime} <- private_for(SnakeBridge.Runtime),
         {:ok, composition} <- private_for(__MODULE__) do
      {:ok, SnakeBridge.Env.bundled_args([{Path.join(runtime, "python"), "snakebridge_guest"},
        {Path.join(composition, "python"), "snakebridge_channel"}], roots, "snakebridge_channel", args)}
    end
  end
  defp launch_args(_, _, _), do: {:error, :invalid_guest_distribution}

  defp valid_options?(opts) do
    keys = [:resolution, :python, :worker_id, :listen, :token_file, :distribution, :module_roots,
      :insecure_loopback, :tls_cert, :tls_key, :client_ca, :session_ttl_ms, :max_frame_bytes,
      :maximum_concurrent_rpcs, :trust_profile, :export_table, :environment_file, :adapters]
    Keyword.keyword?(opts) and match?({:ok, _}, Keyword.validate(opts, keys)) and
      (Keyword.has_key?(opts, :resolution) != Keyword.has_key?(opts, :python)) and
      bounded?(Keyword.get(opts, :session_ttl_ms, 30_000), 300, 300_000) and
      bounded?(Keyword.get(opts, :max_frame_bytes, 8_388_608), 4096, 8_388_608) and
      bounded?(Keyword.get(opts, :maximum_concurrent_rpcs, 32), 2, 128) and
      valid_profile?(Keyword.get(opts, :trust_profile, :contract_bound), opts[:export_table], Keyword.get(opts, :adapters, [])) and
      is_list(Keyword.get(opts, :adapters, [])) and Enum.all?(Keyword.get(opts, :adapters, []), &is_binary/1) and
      is_list(Keyword.get(opts, :module_roots, [])) and
      Enum.all?(Keyword.get(opts, :module_roots, []), &(is_binary(&1) and Path.type(&1) == :absolute))
  end
  defp valid_profile?(:contract_bound, path, []), do: is_binary(path) and Path.type(path) == :absolute
  defp valid_profile?(:trusted_dynamic, nil, []), do: true
  defp valid_profile?(:constrained_service, nil, _), do: true
  defp valid_profile?(_, _, _), do: false

  defp bounded?(value, low, high), do: is_integer(value) and value >= low and value <= high
  defp flags(opts) do
    for {key, flag} <- [session_ttl_ms: "--session-ttl-ms", max_frame_bytes: "--max-frame-bytes",
      maximum_concurrent_rpcs: "--maximum-concurrent-rpcs", trust_profile: "--trust-profile",
      export_table: "--export-table", environment_file: "--environment-file"], value = Keyword.get(opts, key, Map.get(%{session_ttl_ms: 30_000, max_frame_bytes: 8_388_608, maximum_concurrent_rpcs: 32, trust_profile: :contract_bound}, key)), not is_nil(value),
      reduce: [] do
        acc -> acc ++ [flag, to_string(value)]
    end
    |> Kernel.++(Enum.flat_map(Keyword.get(opts, :adapters, []), &["--adapter", &1]))
  end

  def python_paths do
    with {:ok, composition} <- private_for(__MODULE__),
         {:ok, runtime} <- private_for(SnakeBridge.Runtime) do
      {:ok, [Path.join(runtime, "python"), Path.join(composition, "python")] |> Enum.uniq()}
    end
  end

  defp private_for(module) do
    case Application.get_application(module) do
      nil -> {:error, {:owning_application_not_loaded, module}}
      app ->
        case :code.priv_dir(app) do
          path when is_list(path) -> {:ok, List.to_string(path)}
          {:error, reason} -> {:error, {:private_assets_unavailable, app, reason}}
        end
    end
  end

  defp security(opts) do
    case Keyword.get(opts, :insecure_loopback, false) do
      true ->
        if is_binary(opts[:listen]) and (String.starts_with?(opts[:listen], "127.0.0.1:") or String.starts_with?(opts[:listen], "[::1]:")) and
           not Enum.any?([:tls_cert, :tls_key, :client_ca], &Keyword.has_key?(opts, &1)),
          do: {:ok, ["--insecure-loopback"]}, else: {:error, :invalid_loopback_configuration}
      false ->
        cert = Keyword.get(opts, :tls_cert)
        key = Keyword.get(opts, :tls_key)
        ca = Keyword.get(opts, :client_ca)
        if is_binary(cert) and is_binary(key) and (is_nil(ca) or is_binary(ca)) do
          args = ["--tls-cert", cert, "--tls-key", key]
          {:ok, if(ca, do: args ++ ["--client-ca", ca], else: args)}
        else
          {:error, :tls_configuration_required}
        end
      _ -> {:error, :invalid_security_configuration}
    end
  end
end
