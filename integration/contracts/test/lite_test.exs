defmodule Reference.LiteTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Lite
  @moduletag :consumer

  test "unsupported custody, embedded Python and remote authority do not start children" do
    host = start_supervised!({DynamicSupervisor, strategy: :one_for_one})
    assert {:error, %{code: :managed_custody_required}} =
             Lite.connect(host, :python, custody: :sub_independent)
    assert {:error, %{code: :unsupported_language}} =
             Lite.connect(host, :python, transport: :nif, custody: :embedded)
    assert {:error, %{code: :invalid_deployment}} =
             Lite.connect(host, :rust, node: "other-authority")
    assert {:error, %{code: :not_implemented}} =
             Lite.connect(host, :rust, transport: :nif, custody: :embedded)
    assert %{active: 0} = DynamicSupervisor.count_children(host)
  end
end
