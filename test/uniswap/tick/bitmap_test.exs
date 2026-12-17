defmodule Uniswap.Tick.BitmapTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Tick.Bitmap

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Tick.Bitmap

  setup_all do
    %{v3: load("v3_math.json"), v4: load("v4_math.json")}
  end

  for version <- [:v3, :v4] do
    test "next_initialized_tick_within_one_word/4 matches #{version}-core", vectors do
      scenarios = vectors[unquote(version)]["tick_bitmap"]
      assert length(scenarios) >= 5

      for %{"spacing" => spacing, "flips" => flips, "queries" => queries} <- scenarios do
        bitmap =
          Enum.reduce(flips, %{}, fn tick, bitmap ->
            {:ok, bitmap} = Bitmap.flip_tick(bitmap, int(tick), spacing)
            bitmap
          end)

        refute Enum.any?(bitmap, fn {_word, value} -> value == 0 end)

        for q <- queries do
          assert Bitmap.next_initialized_tick_within_one_word(
                   bitmap,
                   int(q["tick"]),
                   spacing,
                   q["lte"]
                 ) ==
                   {int(q["next"]), q["initialized"]},
                 "spacing #{spacing}: #{inspect(q)}"
        end
      end
    end

    test "flip_tick/3 rejects misaligned ticks like #{version}-core", vectors do
      cases = vectors[unquote(version)]["flip_tick_misaligned"]
      assert length(cases) >= 4

      for v <- cases do
        result = Bitmap.flip_tick(%{}, v["tick"], v["spacing"])

        if v["ok"],
          do: assert({:ok, _} = result),
          else: assert(result == {:error, :tick_misaligned})
      end
    end
  end

  test "initialized?/3 reads a flipped tick" do
    {:ok, bitmap} = Bitmap.flip_tick(%{}, -120, 60)
    assert Bitmap.initialized?(bitmap, -120, 60)
    refute Bitmap.initialized?(bitmap, -60, 60)
    {:ok, bitmap} = Bitmap.flip_tick(bitmap, -120, 60)
    assert bitmap == %{}
  end
end
