defmodule Uniswap.Math.LiquidityMathTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Math.LiquidityMath

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Math.LiquidityMath

  setup_all do
    %{v3: load("v3_math.json"), v4: load("v4_math.json")}
  end

  for version <- [:v3, :v4] do
    test "add_delta/2 matches #{version}-core", vectors do
      cases = vectors[unquote(version)]["add_delta"]
      assert length(cases) > 150

      for v <- cases do
        {x, y} = {int(v["x"]), int(v["y"])}
        result = LiquidityMath.add_delta(x, y)

        case v do
          %{"r" => r} ->
            assert result == {:ok, int(r)}, inspect(v)

          %{"err" => err} ->
            # v3-core says LS or LA; v4-core says SafeCastOverflow for both.
            expected = if x + y < 0, do: :liquidity_underflow, else: :liquidity_overflow

            assert expected_error(err, %{
                     {:string, "LS"} => :liquidity_underflow,
                     {:string, "LA"} => :liquidity_overflow,
                     safe_cast_overflow: expected
                   }) == expected

            assert result == {:error, expected}, inspect(v)
        end
      end
    end
  end
end
