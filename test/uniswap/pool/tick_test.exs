defmodule Uniswap.Pool.TickTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Pool.Tick

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Math.FullMath
  alias Uniswap.Pool.Tick

  setup_all do
    %{v3: load("v3_math.json"), v4: load("v4_math.json")}
  end

  for version <- [:v3, :v4] do
    test "max_liquidity_per_tick/2 matches #{version}-core", vectors do
      cases = vectors[unquote(version)]["max_liquidity_per_tick"]
      assert length(cases) > 60

      for v <- cases do
        assert Tick.max_liquidity_per_tick(unquote(version), v["spacing"]) == int(v["r"]),
               inspect(v)
      end
    end
  end

  test "update/7 initializes fee growth outside only at or below the current tick" do
    globals = {100, 200}
    {:ok, ticks, true, 10} = Tick.update(%{}, 0, 0, 10, globals, false)

    assert %Tick{
             fee_growth_outside_0_x128: 100,
             fee_growth_outside_1_x128: 200,
             liquidity_net: 10
           } = ticks[0]

    {:ok, ticks, true, 10} = Tick.update(ticks, 60, 0, 10, globals, true)
    assert %Tick{fee_growth_outside_0_x128: 0, liquidity_net: -10} = ticks[60]

    {:ok, ticks, false, 15} = Tick.update(ticks, 60, 0, 5, {1, 1}, true)

    assert %Tick{fee_growth_outside_0_x128: 0, liquidity_net: -15, liquidity_gross: 15} =
             ticks[60]
  end

  test "update/7 reverts like the contracts" do
    assert Tick.update(%{}, 0, 0, -1, {0, 0}, false) == {:error, :liquidity_underflow}
    assert Tick.update(%{}, 0, 0, 11, {0, 0}, false, 10) == {:error, :tick_liquidity_overflow}

    ticks = %{0 => %Tick{liquidity_gross: 1, liquidity_net: Bitwise.bsl(1, 127) - 1}}
    assert Tick.update(ticks, 0, 0, 1, {0, 0}, false) == {:error, :liquidity_net_overflow}
  end

  test "cross/3 flips fee growth outside, wrapping" do
    ticks = %{0 => %Tick{liquidity_gross: 1, liquidity_net: -7, fee_growth_outside_0_x128: 5}}
    {ticks, -7} = Tick.cross(ticks, 0, {3, 0})
    assert ticks[0].fee_growth_outside_0_x128 == FullMath.sub_u256(3, 5)
    assert ticks[0].fee_growth_outside_1_x128 == 0
  end

  test "fee_growth_inside/5 below, inside and above the range" do
    ticks = %{
      -60 => %Tick{fee_growth_outside_0_x128: 10, fee_growth_outside_1_x128: 1},
      60 => %Tick{fee_growth_outside_0_x128: 4, fee_growth_outside_1_x128: 2}
    }

    assert Tick.fee_growth_inside(ticks, -60, 60, -100, {100, 100}) ==
             {6, FullMath.sub_u256(1, 2)}

    assert Tick.fee_growth_inside(ticks, -60, 60, 0, {100, 100}) == {86, 97}

    assert Tick.fee_growth_inside(ticks, -60, 60, 60, {100, 100}) ==
             {FullMath.sub_u256(4, 10), 1}
  end
end
