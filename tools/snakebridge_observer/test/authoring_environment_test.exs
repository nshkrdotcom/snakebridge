defmodule SnakeBridge.Observer.AuthoringEnvironmentTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Observer.AuthoringEnvironment

  test "the complete authoring tree binds the actual interpreter route and every importable byte" do
    root = Path.join(System.tmp_dir!(), "bridge-author-env-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower))
    File.mkdir!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    File.mkdir!(Path.join(root, "bin"))
    File.mkdir!(Path.join(root, "__pycache__"))
    executable = Path.join(root, "bin/python")
    File.write!(executable, "selected executable fixture bytes")
    bytecode = Path.join(root, "__pycache__/analysis.pyc")
    File.write!(bytecode, "importable original bytecode")
    File.write!(Path.join(root, ".installed-metadata"), "all regular files are authoritative")
    record = AuthoringEnvironment.capture!(root, executable)
    identity = AuthoringEnvironment.identity(record)
    assert Enum.map(record["inventory"], & &1["path"]) ==
      [".installed-metadata", "__pycache__/analysis.pyc", "bin/python"]
    assert AuthoringEnvironment.verify!(root, executable, identity)["sha256"] == identity
    File.write!(bytecode, "changed importable bytecode")
    assert_raise MatchError, fn -> AuthoringEnvironment.verify!(root, executable, identity) end
    assert_raise MatchError, fn -> AuthoringEnvironment.capture!(Path.join(root, "__pycache__"), executable) end
    assert_raise MatchError, fn -> AuthoringEnvironment.verify!(root, executable, String.upcase(identity)) end
  end
end
