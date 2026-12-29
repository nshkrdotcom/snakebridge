# Run with the contract environment and locked observer installed.
Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Observer.Linked
alias SnakeBridge.Compiler.LinkedFrontend

spec =
  Linked.library(
    %{
      "language" => "python",
      "module" => "Probe",
      "runtime_observation" => true,
      "executable" => ContractPaths.python(),
      "modules" => ["gzip"],
      "types" => %{"gzip.compress" => ["bytes", "string"]}
    },
    __DIR__
  )

[observed] = spec.observation["modules"]
%{"checked" => true} = observed["static_analysis"]["stubtest"]
{:ok, rows} = LinkedFrontend.inventory(spec.observation, %{})

for {name, reason} <- [
      {"open", "ambiguous_stub_overload"},
      {"compress", "conflicting_type_policy"}
    ] do
  %{reason: ^reason, projection: nil} = Enum.find(rows, &(&1.route == ["gzip", name]))
end
