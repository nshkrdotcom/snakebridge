import Config

if config_env() in [:independent, :both] do
  file = System.fetch_env!("SNAKEBRIDGE_EXAMPLE_CUSTODY")
  settings = JSON.decode!(File.read!(file))
  config :snakebridge_examples, custody: settings

  if settings["route"] == "local" do
    priv = Application.app_dir(:sub_ind, "priv")
    manifest = JSON.decode!(File.read!(Path.join(priv, "installed-native.json")))
    path = Path.expand(Map.fetch!(settings, "namespace"))

    config :sub_ind,
      independent_namespaces: [
        %{
          id: Base.decode16!(Path.basename(path), case: :lower),
          path: path,
          priv: priv,
          package_version: manifest["package_version"],
          sha256: manifest["sha256"],
          mode: :current
        }
      ]
  end
end
