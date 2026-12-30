import Config

if config_env() in [:independent, :agent, :both] do
  file = System.fetch_env!("SNAKEBRIDGE_EXAMPLE_CUSTODY")
  settings = JSON.decode!(File.read!(file))
  absolute = fn path ->
    :absolute = Path.type(path)
    Path.expand(path)
  end

  settings = Map.update!(settings, "records", absolute)
  config :snakebridge_examples, custody: settings

  if config_env() == :agent do
    "agent" = Map.fetch!(settings, "route")
  else
    "local" = Map.fetch!(settings, "route")
    {:ok, client} = SubIndLocal.client()
    config :snakebridge_examples, local_client: client
    path = absolute.(Map.fetch!(settings, "namespace"))

    config :sub_ind_local,
      independent_namespaces: [
        %{
          id: Base.decode16!(Path.basename(path), case: :lower),
          path: path,
          priv: Path.expand(Application.app_dir(:sub_ind_local, "priv")),
          package_version: Map.fetch!(settings, "package_version"),
          sha256: Map.fetch!(settings, "sha256"),
          audit_dir: absolute.(Map.fetch!(settings, "audit_dir")),
          mode: :current
        }
      ]
  end
end
