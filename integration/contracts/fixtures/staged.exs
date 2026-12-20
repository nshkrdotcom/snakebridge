# Run from an isolated installed consumer after the same generation is packaged.
# Arguments are relative paths inside the staged release, including the venv.
[python, rust, modules, docs] = System.argv()
root = File.cwd!()
for path <- [python, rust, modules, docs] do
  unless Path.type(path) == :relative and ".." not in Path.split(path) and File.exists?(path),
    do: raise("consumer inputs must be staged under the working directory")
end
for module <- [SnakeBridge.Lite, Snakepit.Worker.Direct, Reference.Rust, Reference.Python] do
  beam = module |> :code.which() |> to_string() |> Path.expand()
  unless String.starts_with?(beam, root <> "/"), do: raise("unexpected dependency origin")
end
for module <- ~w(Reference.Python Reference.Rust) do
  unless File.regular?(Path.join(docs, module <> ".html")), do: raise("missing release docs")
end
{:ok, host} = DynamicSupervisor.start_link(strategy: :one_for_one)
admit = fn request, authority ->
  contract = request.requirements.contract
  interfaces = if contract, do: %{contract["operation_id"] => contract["interface_id"]}, else: %{}
  {:ok,
   %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: "staged", isolation: :external, interfaces: interfaces},
   %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: "staged", contract: contract}}
end
{:ok, py} = SnakeBridge.Lite.connect(host, :python, executable: Path.expand(python),
                                      module_roots: [Path.expand(modules)], admission_policy: admit)
{:ok, rs} = SnakeBridge.Lite.connect(host, :rust, executable: Path.expand(rust), admission_policy: admit)
%{status: :completed, value: "staged"} = Reference.Python.echo(py.context, ["staged"], %{})
%{status: :completed, value: 42} = Reference.Rust.increment(rs.context, 41)
:ok = SnakeBridge.Lite.stop(py)
:ok = SnakeBridge.Lite.stop(rs)
