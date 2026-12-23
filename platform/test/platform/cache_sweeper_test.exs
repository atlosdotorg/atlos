defmodule Platform.CacheSweeperTest do
  # Not async: the memoization cache is global
  use ExUnit.Case, async: false

  defmodule Example do
    use Memoize

    defmemo short_lived(x), expires_in: 1 do
      x
    end

    defmemo long_lived(x), expires_in: 60_000 do
      x
    end
  end

  defp cached?(function, args) do
    :ets.tab2list(Memoize.CacheStrategy.Default)
    |> Enum.any?(fn entry -> elem(entry, 0) == {Example, function, args} end)
  end

  test "removes expired results, but keeps the others" do
    Example.short_lived("a")
    Example.long_lived("a")
    assert cached?(:short_lived, ["a"])
    assert cached?(:long_lived, ["a"])

    start_supervised!({Platform.CacheSweeper, name: :test_sweeper, interval: 20})
    Process.sleep(200)

    refute cached?(:short_lived, ["a"])
    assert cached?(:long_lived, ["a"])
  end
end
