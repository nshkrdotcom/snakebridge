# Materialize production package metadata from the actual Mix projects.
Mix.start()
[stage | paths] = System.argv()

projects =
  for path <- paths, into: %{} do
    app = path |> Path.basename() |> String.to_atom()

    Mix.Project.in_project(app, path, fn mod ->
      config = Mix.Project.config()
      ^app = config[:app]
      {app, {config, mod.application(), path}}
    end)
  end

for {app, {config, application, path}} <- projects do
  deps =
    for dep <- config[:deps],
        {name, req, opts} =
          (case dep do
             {name, opts} when is_list(opts) -> {name, nil, opts}
             {name, req} -> {name, req, []}
             triple -> triple
           end),
        :prod in List.wrap(Keyword.get(opts, :only, :prod)) do
      if source = opts[:path] do
        {target, _, expected} = Map.fetch!(projects, name)
        expected = Path.expand(expected)
        ^expected = Path.expand(source, path)
        {name, "== " <> target[:version], Keyword.drop(opts, [:path])}
      else
        {name, req, opts}
      end
    end

  dest = Path.join(stage, Atom.to_string(app))
  repository = path |> Path.dirname() |> Path.dirname() |> Path.basename()

  package = [
    licenses: ["MIT"],
    links: %{"GitHub" => "https://github.com/nshkrdotcom/#{repository}"},
    files: ["mix.exs" | File.ls!(dest)]
  ]

  project =
    config
    |> Keyword.take([:app, :version, :elixir, :compilers, :boundary])
    |> Keyword.merge(
      package: package,
      deps: deps,
      description: config[:description] || "#{repository} · #{app}"
    )

  root = if config[:sub_source_root], do: "[sub_source_root: __DIR__] ++ ", else: ""

  File.write!(Path.join(dest, "mix.exs"), """
  defmodule Candidate.#{Macro.camelize(to_string(app))} do
    use Mix.Project
    def project, do: #{root}#{inspect(project, limit: :infinity)}
    def application, do: #{inspect(application)}
  end
  """)
end

key = :public_key.generate_key({:rsa, 2048, 65537})

File.write!(
  Path.join(stage, "key.pem"),
  :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, key)])
)
