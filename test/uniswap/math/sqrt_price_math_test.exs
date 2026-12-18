defmodule Uniswap.Math.SqrtPriceMathTest do
  use ExUnit.Case, async: true

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Math.SqrtPriceMath

  setup_all do
    %{v3: load("v3_math.json"), v4: load("v4_math.json")}
  end

  for version <- [:v3, :v4] do
    test "next-price functions match #{version}-core", vectors do
      cases = vectors[unquote(version)]["next_sqrt_price"]
      assert length(cases) > 500

      for v <- cases do
        args = [int(v["p"]), int(v["l"]), int(v["amount"]), v["zero_for_one"]]

        result =
          if v["input"],
            do: apply(SqrtPriceMath, :get_next_sqrt_price_from_input, args),
            else: apply(SqrtPriceMath, :get_next_sqrt_price_from_output, args)

        assert_vector(result, v)
      end
    end

    test "unsigned amount deltas match #{version}-core", vectors do
      cases = vectors[unquote(version)]["amount_delta"]
      assert length(cases) > 400

      for v <- cases do
        {a, b, l, up} = {int(v["a"]), int(v["b"]), int(v["l"]), v["up"]}

        result =
          case v["token"] do
            0 -> SqrtPriceMath.get_amount_0_delta(a, b, l, up)
            1 -> {:ok, SqrtPriceMath.get_amount_1_delta(a, b, l, up)}
          end

        assert_vector(result, v)
      end
    end

    test "signed amount deltas match #{version}-core", vectors do
      cases = vectors[unquote(version)]["amount_delta_signed"]
      assert length(cases) > 200

      for v <- cases do
        {a, b, l} = {int(v["a"]), int(v["b"]), int(v["l"])}

        result =
          case v["token"] do
            0 -> SqrtPriceMath.get_amount_0_delta(a, b, l)
            1 -> {:ok, SqrtPriceMath.get_amount_1_delta(a, b, l)}
          end

        # v4-core returns the caller's side, the negation of v3-core's.
        expected = if unquote(version) == :v4, do: -int(v["r"]), else: int(v["r"])
        assert result == {:ok, expected}, inspect(v)
      end
    end
  end

  test "the v3-core spec cases" do
    q96 = Bitwise.bsl(1, 96)

    assert SqrtPriceMath.get_next_sqrt_price_from_input(q96, 10 ** 18, div(10 ** 18, 10), false) ==
             {:ok, 87_150_978_765_690_771_352_898_345_369}

    assert SqrtPriceMath.get_next_sqrt_price_from_input(q96, 10 ** 18, div(10 ** 18, 10), true) ==
             {:ok, 72_025_602_285_694_852_357_767_227_579}

    assert SqrtPriceMath.get_amount_0_delta(
             q96,
             87_150_978_765_690_771_352_898_345_369,
             10 ** 18,
             true
           ) ==
             {:ok, 90_909_090_909_090_910}
  end

  defp assert_vector(result, %{"r" => r} = v), do: assert(result == {:ok, int(r)}, inspect(v))

  defp assert_vector(result, %{"err" => err} = v) do
    assert revert_matches?(result, expected_error(err)), "#{inspect(v)} got #{inspect(result)}"
  end
end
