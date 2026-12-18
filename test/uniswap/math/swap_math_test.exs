defmodule Uniswap.Math.SwapMathTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Math.SwapMath

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Math.SwapMath

  setup_all do
    %{v3: load("v3_math.json"), v4: load("v4_math.json")}
  end

  for version <- [:v3, :v4] do
    test "compute_swap_step/6 matches #{version}-core", vectors do
      cases = vectors[unquote(version)]["swap_step"]
      assert length(cases) > 800

      for v <- cases do
        result =
          SwapMath.compute_swap_step(
            unquote(version),
            int(v["current"]),
            int(v["target"]),
            int(v["l"]),
            int(v["remaining"]),
            int(v["fee"])
          )

        case v do
          %{"next" => next} ->
            expected =
              {int(next), int(v["amount_in"]), int(v["amount_out"]), int(v["fee_amount"])}

            assert result == {:ok, expected}, inspect(v)

          %{"err" => err} ->
            assert revert_matches?(result, expected_error(err)),
                   "#{inspect(v)} got #{inspect(result)}"
        end
      end
    end
  end

  test "get_sqrt_price_target/3 matches v4-core", vectors do
    cases = vectors.v4["sqrt_price_target"]
    assert length(cases) >= 50

    for v <- cases do
      assert SwapMath.get_sqrt_price_target(v["zero_for_one"], int(v["next"]), int(v["limit"])) ==
               int(v["r"]),
             inspect(v)
    end
  end
end
