defmodule SnakeBridge.PublicationTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Build

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "sb-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      )

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{tmp_dir: dir}
  end

  test "nested publication is complete and an existing destination is immutable", %{tmp_dir: dir} do
    dest = Path.join([dir, "absent", "generation"])

    build = fn stage ->
      File.write!(Path.join(stage, "complete"), "ready")
      {:ok, :done}
    end

    assert {:ok, :done} = Build.publish(dest, build)
    assert {:error, :destination_exists} = Build.publish(dest, build)
    assert File.read!(Path.join(dest, "complete")) == "ready"
    assert Path.wildcard(dest <> ".stage-*") == []

    assert {:error, :empty_publication} =
             Build.publish(Path.join(dir, "empty"), fn _ -> {:ok, :empty} end)
  end

  test "racing builders publish one complete tree with normalized loser", %{tmp_dir: dir} do
    parent = self()
    dest = Path.join(dir, "one")

    tasks =
      for value <- ["left", "right"] do
        Task.async(fn ->
          Build.publish(dest, fn stage ->
            File.write!(Path.join(stage, "complete"), value)
            send(parent, {:ready, self()})

            receive do
              :publish -> {:ok, value}
            end
          end)
        end)
      end

    assert_receive {:ready, a}
    assert_receive {:ready, b}
    send(a, :publish)
    send(b, :publish)
    results = Task.await_many(tasks)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :destination_exists})) == 1
    {:ok, winner} = Enum.find(results, &match?({:ok, _}, &1))
    assert File.read!(Path.join(dest, "complete")) == winner
    assert Path.wildcard(dest <> ".stage-*") == []
  end

  test "an existing empty directory is not a reusable publication destination", %{tmp_dir: dir} do
    dest = Path.join(dir, "existing")
    File.mkdir!(dest)

    assert {:error, :destination_exists} =
             Build.publish(dest, fn _ -> flunk("builder must not run") end)

    assert File.ls!(dest) == []
  end

  test "failures and exceptions leave no stage or destination", %{tmp_dir: dir} do
    dest = Path.join(dir, "bad")

    assert {:error, :witness} =
             Build.publish(dest, fn stage ->
               File.write!(Path.join(stage, "partial"), "bad")
               {:error, :witness}
             end)

    assert_raise RuntimeError, fn -> Build.publish(dest, fn _ -> raise "witness" end) end
    refute File.exists?(dest)
    assert Path.wildcard(dest <> ".stage-*") == []
  end

  test "oversized ETF input is rejected before decoding", %{tmp_dir: dir} do
    file = Path.join(dir, "oversized.etf")
    File.write!(file, <<131, 109, 0, 0, 0, 1>> <> :binary.copy("x", 16_777_216))
    assert {:error, {:input_limit_or_format, ^file}} = Build.read_data(file)
  end
end
