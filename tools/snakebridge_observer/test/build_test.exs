defmodule SnakeBridge.BuildTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Build

  test "publication commits an immutable complete generation and detects content corruption" do
    root = Path.join(System.tmp_dir!(), "snakebridge-build-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    input = Path.join(root, "observations.etf")
    selection = Path.join(root, "selection.etf")
    destination = Path.join(root, "generation")
    environment = %{
      "schema" => "snakebridge.environment/1",
      "observer" => %{"name" => "fixture", "version" => "1", "content_sha256" => "unknown"},
      "python" => %{"implementation" => "cpython", "version" => "3.12.0", "cache_tag" => "cpython-312",
                    "platform" => "linux-x86_64", "soabi" => "cpython-312-x86_64-linux-gnu"},
      "modules" => [%{"identity" => ["math"], "origin" => "built-in", "content_sha256" => "unknown"}],
      "manifest_sha256" => "unknown", "stubs" => "not_observed"
    }
    observation = %{"schema" => "snakebridge.observation/1", "environment" => environment, "symbols" => [%{
      "identity" => ["math", "sqrt"], "kind" => "call",
      "provenance" => %{"source" => "recorded"}, "signatures" => "unknown"
    }]}
    selected = [%{"module" => "Example.Math", "name" => "sqrt", "identity" => ["math", "sqrt"]}]
    File.write!(input, :erlang.term_to_binary(observation))
    File.write!(selection, :erlang.term_to_binary(selected))
    assert {:ok, manifest} = Build.generate(input, selection, destination, namespace: "Example", reserved_modules: [])
    assert {:ok, ^manifest} = Build.verify(destination)
    assert manifest["environment"] == environment
    assert {:ok, ^manifest} = Build.verify(destination, observations: input, selections: selection)
    # Verification compares supplied observation bytes after normalization of
    # external-term encoding. Changed evidence invalidates the pinned context.
    changed = put_in(observation, ["environment", "python", "version"], "3.13.0")
    File.write!(input, :erlang.term_to_binary(changed))
    assert {:error, :observation_context_changed} = Build.verify(destination, observations: input, selections: selection)
    File.write!(input, :erlang.term_to_binary(observation))
    File.write!(Path.join(destination, "unexpected.ex"), "defmodule Unexpected do end")
    assert {:error, :generation_file_set_changed} = Build.verify(destination)
    File.rm!(Path.join(destination, "unexpected.ex"))
    assert {:error, :destination_exists} = Build.generate(input, selection, destination, namespace: "Example", reserved_modules: [])
    [file] = manifest["files"]
    File.write!(Path.join(destination, file["path"]), "defmodule Corrupt do end")
    assert {:error, {:hash_mismatch, _}} = Build.verify(destination)
  end

  test "a partial directory without a commit manifest cannot be selected" do
    root = Path.join(System.tmp_dir!(), "snakebridge-partial-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    File.write!(Path.join(root, "partial.ex"), "defmodule Partial do end")
    assert {:error, {:read_failed, _, :enoent}} = Build.verify(root)
  end
end
