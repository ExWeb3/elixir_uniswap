defmodule Uniswap.Math.FullMathTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Math.FullMath

  import Bitwise
  import Uniswap.Test.GoldenVectors

  alias Uniswap.Math.FullMath

  setup_all do
    %{v3: load("v3_math.json"), v4: load("v4_math.json")}
  end

  for version <- [:v3, :v4] do
    test "mul_div/3 and mul_div_rounding_up/3 match #{version}-core", vectors do
      cases = vectors[unquote(version)]["mul_div"]
      assert length(cases) > 300

      for v <- cases do
        {a, b, d} = {int(v["a"]), int(v["b"]), int(v["d"])}

        result =
          if v["up"], do: FullMath.mul_div_rounding_up(a, b, d), else: FullMath.mul_div(a, b, d)

        case v do
          %{"r" => r} ->
            assert result == {:ok, int(r)}, inspect(v)

          %{"err" => _} ->
            # FullMath reverts without a reason; the condition decides the atom.
            expected = if d == 0, do: :division_by_zero, else: :mul_div_overflow
            assert result == {:error, expected}, inspect(v)
        end
      end
    end
  end

  test "wrapping helpers wrap at 2^256" do
    max = FullMath.uint256_max()
    assert FullMath.add_u256(max, 2) == 1
    assert FullMath.sub_u256(1, 2) == max
    assert FullMath.mul_u256(1 <<< 255, 2) == 0
    assert FullMath.div_rounding_up(7, 2) == 4
    assert FullMath.div_rounding_up(8, 2) == 4
    assert FullMath.div_rounding_up(8, 0) == 0
  end
end
