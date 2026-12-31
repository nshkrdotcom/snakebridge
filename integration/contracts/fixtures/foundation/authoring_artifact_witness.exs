# Separate authoring consumer: no runtime/Core/worker modules are loaded.
defmodule SnakeBridge.AuthoringArtifactWitness do
  @languages ~w(python rust)
  def run(input, generated) do
    for lang <- @languages do
      a = get_in(input,["authoring",lang]) || raise "authoring evidence required"
      verify(a["inventory_path"],a["inventory_sha256"])
      observation = JSON.decode!(File.read!(a["inventory_path"]))
      language = if lang == "python", do: :python, else: :rust
      spec = case a["frontend"] do
        "linked" ->
          # Recorded DiscoveryIR is data from the approved observer, not executable
          # adapter code. Recreate the same closed language policy deterministically.
          library = SnakeBridge.Compiler.LinkedFrontend.library(language,
            generated[lang]["module"], observation["modules"], decode_policy(a["policy"] || %{}))
          Map.merge(library, %{preferred: a["preferred"], deployment_policy: a["deployment_policy"]})
        "reflection" ->
          %{language: language, module: generated[lang]["module"], observation: observation,
            preferred: a["preferred"], deployment_policy: a["deployment_policy"]}
      end
      {:ok,plan} = apply(SnakeBridge.Compiler.Surface,:plan,[[spec],:preferred])
      true = plan.id == a["plan_id"]
      {:ok,[build]} = apply(SnakeBridge.Compiler.Surface,:emit,[plan,a["plan_id"]])
      [wrapper] = build.elixir
      true = sha(wrapper.source) == generated[lang]["wrapper_sha256"]
      %{language: lang,plan_id: plan.id,generated: true}
    end
  end

  defp decode_policy(policy) do
    allowed = ~w(readers documents keywords conversions rename resources consume ignore_variadic types alternatives)a
    Map.new(policy, fn {key, value} ->
      atom = Enum.find(allowed, &(Atom.to_string(&1) == key)) || raise "unknown authoring policy"
      value = if atom in [:readers, :keywords, :conversions, :rename, :types, :alternatives],
        do: Map.new(value, fn %{"route" => route, "value" => item} -> {route, item} end), else: value
      {atom, value}
    end)
  end
  defp verify(path, expected) do
    true = is_binary(path) and Path.type(path) == :absolute
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size <= 16_777_216 and sha(File.read!(path)) == expected
  end
  defp sha(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
end
Mix.Task.run("app.config")
{options, []} = OptionParser.parse!(System.argv(), strict: [graph: [:string, :keep], inputs: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:graph, :inputs]
"authoring" = Keyword.fetch!(options, :graph)
input = JSON.decode!(File.read!(Keyword.fetch!(options, :inputs)))
true = input["schema"] == "snakebridge.artifact-inputs/1"
for module <- [Snakepit.Core, Snakepit.Direct, SnakeBridge.Runtime, Sub], do: false = Code.ensure_loaded?(module)
for app <- [:snakebridge_compiler, :snakebridge_env, :snakebridge_observer], do: {:ok, _} = Application.ensure_all_started(app)
true = Enum.sort(Map.keys(input["generated"])) == ~w(python rust)
facts = SnakeBridge.AuthoringArtifactWitness.run(input, input["generated"])
IO.puts(JSON.encode!(%{schema: "snakebridge.artifact-result/1", graph: "authoring", status: "passed", observations: facts}))
