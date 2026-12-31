defmodule Mix.Tasks.Snakebridge.Qualify do
  use Mix.Task
  alias SnakeBridge.Qualification.{Freeze, Manifest, Results, Runner}
  @shortdoc "Freeze, execute and verify the independent two-batch FFI campaign"
  @moduledoc """
  Run in integration/contracts. All output directories must be fresh. Frozen
  package inputs come from `snakepit.packages`; this task never packages SDKs.

      mix snakebridge.qualify develop --manifest PATH --out DIR
      mix snakebridge.qualify freeze --manifest PATH --out FILE
      mix snakebridge.qualify run --batch PATH --frozen FILE --host linux|windows --out FILE
      mix snakebridge.qualify verify --results DIR --require-hosts linux,windows --require-batches 1,2

  A partial native-host run is a recorded observation. Complete verification
  always checks both languages in both disjoint batches on Linux and Windows.
  """
  def run([action | args]) do
    opts = parse!(action, args)
    if action in ~w(tools develop freeze run) do
      SnakeBridge.Qualification.Operation.run!("snakebridge.qualify " <> action, fn -> execute(action, opts) end)
    else
      execute(action, opts)
    end
  end
  def run(_), do: Mix.raise("expected an FFI action")

  @doc false
  def parse!(action, args) do
    {opts, []} = OptionParser.parse!(args, strict: [manifest: [:string, :keep], out: [:string, :keep], batch: [:string, :keep],
      frozen: [:string, :keep], host: [:string, :keep], results: [:string, :keep], require_hosts: [:string, :keep], require_batches: [:string, :keep]])
    true = length(opts) == length(Enum.uniq_by(opts, &elem(&1, 0)))
    {required, allowed} = case action do
      name when name in ~w(tools develop freeze) -> {[:manifest, :out], [:manifest, :out]}
      "run" -> {[:batch, :frozen, :host, :out], [:batch, :frozen, :host, :out]}
      "verify" -> {[:results], [:results, :require_hosts, :require_batches]}
      _ -> raise ArgumentError, "unknown FFI qualification action"
    end
    true = required -- Keyword.keys(opts) == [] and Keyword.keys(opts) -- allowed == []
    opts
  end

  defp execute(action, opts) do
    Mix.Task.run("compile")
    result = case action do
      "tools" -> Freeze.capture_tools(Keyword.fetch!(opts, :manifest), Keyword.fetch!(opts, :out))
      "develop" -> Runner.development(Keyword.fetch!(opts, :manifest), Keyword.fetch!(opts, :out))
      "freeze" -> Freeze.create(Keyword.fetch!(opts, :manifest), Keyword.fetch!(opts, :out))
      "run" ->
        true = Keyword.fetch!(opts, :host) == Manifest.host!()
        output = Keyword.fetch!(opts, :out)
        record = Runner.run(Keyword.fetch!(opts, :batch), Keyword.fetch!(opts, :frozen), output <> ".artifacts")
        Manifest.write!(output, record)
        record
      "verify" ->
        hosts = String.split(Keyword.get(opts, :require_hosts, "linux,windows"), ",")
        batches = String.split(Keyword.get(opts, :require_batches, "1,2"), ",") |> Enum.map(&String.to_integer/1)
        Results.verify_directory(Keyword.fetch!(opts, :results), hosts, batches)
      _ -> Mix.raise("expected develop, freeze, run or verify")
    end
    Mix.shell().info(Manifest.canonical(result))
    passed = case result["schema"] do
      "snakebridge.ffi.tools/1" -> result["state"] == "executed_passed"
      "snakebridge.ffi.freeze/1" -> true
      "snakebridge.ffi.oracle-inventory/1" -> result["status"] == "executed_passed"
      "snakebridge.ffi.results/1" -> Enum.all?(~w(python rust), fn lang -> result["families"] |> Enum.filter(&(&1["language"] == lang)) |> Results.score() |> Results.passed?() end)
      "snakebridge.ffi.aggregate/1" -> result["state"] == "passed" and Enum.sort(Enum.uniq(Enum.map(result["cells"], & &1["host"]))) == ~w(linux windows) and Enum.sort(Enum.uniq(Enum.map(result["cells"], & &1["batch"]))) == [1,2]
    end
    unless passed, do: Mix.raise("FFI qualification remains failed or open; receipts retained")
  end
end
