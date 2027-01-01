# Case-local fixture installation and author-approved admission, never packaged runtime code.
defmodule FixtureInstallation do
  def signing(entry, policy \\ nil) do
    cond do
      policy ->
        Map.put(entry, "windows_signing", policy)

      match?({:win32, _}, :os.type()) and System.get_env("SUB_DEV_SIGNING") == "required" ->
        Map.put_new(entry, "windows_signing", :development)

      true ->
        entry
    end
  end

  def principal,
    do: %{
      "kind" => "local_host",
      "subject" => "application",
      "tenant" => nil,
      "delegation_id" => nil
    }

  def transport(entry, root) do
    path = Path.expand(Map.fetch!(entry, "guest_transport"), root)

    config = %{
      "kind" => "managed",
      "bootstrap" => true,
      "qualified_linked_custody" => true,
      "principal_policies" => %{entry["handler"]["session_principal_policy_ref"] => principal()}
    }

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, JSON.encode!(config))

    File.write!(
      path <> ".leased.json",
      JSON.encode!(%{config | "qualified_linked_custody" => false})
    )

    File.write!(
      path <> ".local.json",
      JSON.encode!(%{config | "kind" => "local", "qualified_linked_custody" => false})
    )

    entry
  end

  def leased_binding(releases, language) do
    pin = File.read!(Path.join(releases, language <> ".pin"))
    binding = Path.join([releases, "bindings", pin <> ".json"])
    approved = JSON.decode!(File.read!(binding))

    for suffix <- [".leased.json", ".local.json"],
        do:
          File.write!(
            binding <> suffix,
            JSON.encode!(Map.update!(approved, "guest_transport", &(&1 <> suffix)))
          )
  end

  def select(profile, custody, {:local, _relay}), do: select(profile, custody, :local)

  def select(%{binding: {:local, path}} = profile, _custody, :local),
    do: %{profile | binding: {:local, path <> ".local.json"}}

  def select(%{binding: {:local, path}} = profile, %{provider: Snakepit.Sub.Independent}, :stdio),
    do: %{profile | binding: {:local, path <> ".leased.json"}}

  def select(profile, _, _), do: profile

  def options(opts) do
    profile =
      select(
        Keyword.fetch!(opts, :profile),
        Keyword.fetch!(opts, :custody),
        Keyword.get(opts, :channel, :stdio)
      )

    id = Keyword.get(opts, :id, profile.language)
    {:ok, resolved} = SnakeBridge.Launch.resolve(profile)

    opts
    |> Keyword.put(:profile, profile)
    |> Keyword.put(:id, id)
    |> Keyword.put(:principal, principal())
    |> Keyword.put(:admission_policy, policy(resolved, id))
  end

  def policy(resolved, deployment_id) do
    bindings = Map.new(resolved.entries, &{&1["ref"], &1["binding_id"]})

    fn request, authority, access ->
      ordinary =
        access.catalog_id == resolved.release and access.deployment_id == deployment_id and
          Map.get(bindings, access.dispatch.ref) == access.binding_id and
          not is_nil(access.binding_id)

      control =
        is_nil(access.dispatch.ref) and access.dispatch.namespace == "snakepit.resource" and
          access.dispatch.name in ~w(open_scope close_scope release)

      if access.principal == Snakepit.Core.Principal.local() and (ordinary or control) do
        {:ok,
         %Snakepit.Core.Admission.Evidence{
           authority: authority,
           deployment_id: deployment_id,
           bindings: bindings,
           isolation: :external,
           capabilities: resolved.handler["capabilities"]
         },
         %Snakepit.Core.Admission.Grant{
           authority: authority,
           deployment_id: deployment_id,
           request: request,
           access: access
         }}
      else
        {:error, Snakepit.Core.Error.new(:admission_denied)}
      end
    end
  end
end
