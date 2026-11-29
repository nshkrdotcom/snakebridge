defmodule SnakeBridge.Guest do
  @moduledoc """
  Construct a Python launch profile without starting a process or installing an
  environment. Snakepit's language-neutral lifecycle component consumes command,
  arguments and environment. External managers can run the same command.

  TLS is the default. Insecure loopback is a named local-test choice enforced
  again by the Python channel; remote plaintext is never inferred from a URL.
  """

  def profile(opts) when is_list(opts) do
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
         true <- is_binary(worker) and is_binary(listen) and is_binary(token_file),
         {:ok, security} <- security(opts),
         {:ok, environment} <- launch_environment(resolution, Keyword.get(opts, :distribution, :bundled)) do
      prefix = if Keyword.get(opts, :distribution, :bundled) == :installed, do: ["-I"], else: []
      args = prefix ++ ["-m", "snakebridge_channel", "--listen", listen, "--worker-id", worker,
              "--token-file", token_file] ++ security ++ flags(opts)
      {:ok, [command: resolution.executable, args: args, env: environment]}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_guest_profile}
    end
  end

  defp launch_environment(resolution, :installed), do: {:ok, resolution.environment}
  defp launch_environment(resolution, :bundled) do
    with {:ok, paths} <- python_paths() do
      separator = if match?({:win32, _}, :os.type()), do: ";", else: ":"
      {:ok, [{"PYTHONPATH", Enum.join(paths, separator)} | resolution.environment]}
    end
  end
  defp launch_environment(_, _), do: {:error, :invalid_guest_distribution}
  defp flags(opts) do
    for {key, flag} <- [session_ttl_ms: "--session-ttl-ms", max_frame_bytes: "--max-frame-bytes",
      maximum_concurrent_rpcs: "--maximum-concurrent-rpcs", trust_profile: "--trust-profile",
      environment_file: "--environment-file"], value = Keyword.get(opts, key), not is_nil(value),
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
      true -> {:ok, ["--insecure-loopback"]}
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
    end
  end
end
