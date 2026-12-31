defmodule ExampleCustody do
  def resolve(%{"route" => "local"} = s, p) do
    c = Application.fetch_env!(:snakebridge_examples, :local_client)

    {p,
     %{
       provider: Snakepit.Sub.Independent,
       client: c,
       namespace: Base.decode16!(Path.basename(s["namespace"]), case: :lower),
       containment: SubCore.Channel.containment(),
       record: s["records"]
     }}
  end

  def resolve(%{"route" => "agent", "host" => host} = s, p) do
    route = %{
      address: s["address"],
      port: s["port"],
      data_address: Map.fetch!(s, "data_address"),
      data_port: Map.fetch!(s, "data_port"),
      server_name: Map.fetch!(s, "server_name"),
      certfile: s["certfile"],
      keyfile: s["keyfile"],
      cacertfile: s["cacertfile"],
      profiles: s["profiles"]
    }

    {:ok, c} = SubIndRemote.client(route: {:agent, host}, routes: %{host => route})
    guest = Map.fetch!(s["guests"], p.language)

    profile = %{
      language: p.language,
      digest: p.digest,
      exports: p.exports,
      manifest: Path.expand(guest["manifest"]),
      manifest_sha256: guest["manifest_sha256"],
      binding: {:remote, %{manifest: Map.fetch!(guest, "target_manifest"), transport: Map.fetch!(guest, "target_transport")}}
    }

    scope =
      case s["containment"] do
        "strong" -> :strong
        "group" -> :group
      end

    {profile,
     %{
       provider: Snakepit.Sub.Independent,
       client: c,
       namespace: Base.decode16!(s["namespace"], case: :lower),
       containment: scope,
       profile: p.language,
       record: s["records"]
     }}
  end
end
