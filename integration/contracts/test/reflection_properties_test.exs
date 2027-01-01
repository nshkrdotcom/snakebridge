defmodule SnakeBridge.ReflectionPropertiesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  @moduletag :slow
  @moduletag :reflection_history
  @moduletag timeout: 600_000
  defp action do
    one_of([
      bind(member_of(~w(box cursor)), fn kind ->
        map(list_of(integer(-100..100), max_length: 8), &%{"kind" => kind, "values" => &1})
      end),
      bind(member_of(~w(attr append release alias stale next close_cursor)), fn kind ->
        map(tuple({integer(0..31), integer(-100..100)}), fn {index, value} ->
          %{"kind" => kind, "index" => index, "value" => value}
        end)
      end),
      map(
        tuple(
          {boolean(), one_of([integer(-100..100), constant(nil)]), integer(-100..100),
           integer(-100..100), boolean()}
        ),
        fn {omit, value, a, b, reverse} ->
          pairs = [["alpha", a], ["omega", b]]

          %{
            "kind" => "kwargs",
            "omit" => omit,
            "value" => value,
            "pairs" => if(reverse, do: Enum.reverse(pairs), else: pairs)
          }
        end
      ),
      map(
        member_of(~w(bigint bytes tuple dict set frozenset nan)),
        &%{"kind" => "rich", "name" => &1}
      ),
      constant(%{"kind" => "error"})
    ])
  end

  property "real ABI2 preserves ordered kwargs, omission, rich values, aliases and cursor retirement against independent native/model histories" do
    seed = ExUnit.configuration()[:seed]

    output =
      System.get_env("SNAKEBRIDGE_FOUNDATION_OUTPUT") ||
        Path.join(
          System.tmp_dir!(),
          "bridge-reflection-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
        )

    identities = Map.take(System.get_env(), ["GIT_COMMIT"])

    check all(tail <- list_of(action(), max_length: 18), max_runs: 100) do
      actions = [
        %{"kind" => "box", "values" => [1]},
        %{"kind" => "cursor", "values" => [2]} | tail
      ]

      :ok = SnakeBridge.Foundation.ReflectionHistory.check!(actions, seed, output, identities)
    end
  end

  test "every rich value and omission discriminator has an actual independent native comparison" do
    actions =
      [%{"kind" => "box", "values" => [1]}, %{"kind" => "cursor", "values" => [2]}] ++
        Enum.map(
          ~w(bigint bytes tuple dict set frozenset nan),
          &%{"kind" => "rich", "name" => &1}
        ) ++
        [
          %{
            "kind" => "kwargs",
            "omit" => true,
            "value" => nil,
            "pairs" => [["omega", 2], ["alpha", 1]]
          },
          %{
            "kind" => "kwargs",
            "omit" => false,
            "value" => nil,
            "pairs" => [["alpha", 1], ["omega", 2]]
          },
          %{"kind" => "error"}
        ]

    assert_history(actions)
  end

  test "real aliases, mutation, stale references and terminal cursor finalization remain distinct" do
    actions = [
      %{"kind" => "box", "values" => [1]},
      %{"kind" => "cursor", "values" => [2]},
      %{"kind" => "alias", "index" => 0},
      %{"kind" => "append", "index" => 1, "value" => 3},
      %{"kind" => "attr", "index" => 0},
      %{"kind" => "stale", "index" => 0},
      %{"kind" => "next", "index" => 0},
      %{"kind" => "next", "index" => 0},
      %{"kind" => "next", "index" => 0},
      %{"kind" => "cursor", "values" => [4]},
      %{"kind" => "close_cursor", "index" => 1},
      %{"kind" => "close_cursor", "index" => 1},
      %{"kind" => "release", "index" => 0},
      %{"kind" => "attr", "index" => 1}
    ]

    assert_history(actions)
  end

  defp assert_history(actions) do
    output =
      System.get_env("SNAKEBRIDGE_FOUNDATION_OUTPUT") ||
        Path.join(
          System.tmp_dir!(),
          "bridge-reflection-fixed-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
        )

    identities = Map.take(System.get_env(), ["GIT_COMMIT"])

    assert :ok ==
             SnakeBridge.Foundation.ReflectionHistory.check!(
               actions,
               ExUnit.configuration()[:seed],
               output,
               identities
             )
  end
end
