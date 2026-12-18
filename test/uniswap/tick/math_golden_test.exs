defmodule Uniswap.Tick.MathGoldenTest do
  # The pool engine reuses `Uniswap.Tick.Math` for both versions; v4-core's
  # TickMath must agree with it.
  use ExUnit.Case, async: true

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Tick.Math, as: TickMath

  setup_all do
    %{v4: load("v4_math.json")}
  end

  test "sqrt_ratio_at_tick/1 matches v4-core getSqrtPriceAtTick", %{v4: vectors} do
    cases = vectors["sqrt_price_at_tick"]
    assert length(cases) >= 100

    for v <- cases do
      assert TickMath.sqrt_ratio_at_tick(int(v["tick"])) == {:ok, int(v["r"])}, inspect(v)
    end
  end

  test "tick_at_sqrt_ratio/1 matches v4-core getTickAtSqrtPrice", %{v4: vectors} do
    cases = vectors["tick_at_sqrt_price"]
    assert length(cases) >= 100

    for v <- cases do
      assert TickMath.tick_at_sqrt_ratio(int(v["p"])) == {:ok, int(v["r"])}, inspect(v)
    end
  end
end
