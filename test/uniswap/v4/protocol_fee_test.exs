defmodule Uniswap.V4.ProtocolFeeTest do
  use ExUnit.Case, async: true
  doctest Uniswap.V4.ProtocolFee

  import Uniswap.Test.GoldenVectors

  alias Uniswap.V4.ProtocolFee

  setup_all do
    %{v4: load("v4_math.json")}
  end

  test "calculate_swap_fee/2 matches v4-core", %{v4: vectors} do
    cases = vectors["calculate_swap_fee"]
    assert length(cases) > 100

    for v <- cases do
      assert ProtocolFee.calculate_swap_fee(int(v["protocol_fee"]), int(v["lp_fee"])) ==
               int(v["r"]),
             inspect(v)
    end
  end

  test "valid?/1 matches v4-core", %{v4: vectors} do
    cases = vectors["valid_protocol_fee"]
    assert length(cases) >= 40
    assert Enum.any?(cases, & &1["valid"]) and not Enum.all?(cases, & &1["valid"])

    for v <- cases do
      assert ProtocolFee.valid?(int(v["packed"])) == v["valid"], inspect(v)
    end
  end

  test "split_step_fee/4 gives the whole fee to the protocol when the LP fee is zero" do
    assert ProtocolFee.split_step_fee(1_000, 1, 1_000, 1_000) == {0, 1}
    assert ProtocolFee.split_step_fee(1_000, 7, 0, 3_000) == {7, 0}
  end

  test "pack/1 and unpack/1 round-trip" do
    assert {1000, 1} |> ProtocolFee.pack() |> ProtocolFee.unpack() == {1000, 1}
  end

  describe "lp_fee_for_swap_fee/2" do
    test "round-trips random protocol and LP fees to the smallest LP fee" do
      # Every 12-bit protocol fee, and the valid ones (at most 1,000 pips) more often.
      pairs = draws({17, 12, 2026}, 3_000, 0xFFF, 1_000_000)
      pairs = pairs ++ draws({1, 2, 3}, 3_000, 1_000, 1_000_000)

      for {protocol_fee, lp_fee} <- pairs do
        swap_fee = ProtocolFee.calculate_swap_fee(protocol_fee, lp_fee)
        assert {:ok, found} = ProtocolFee.lp_fee_for_swap_fee(protocol_fee, swap_fee)

        assert ProtocolFee.calculate_swap_fee(protocol_fee, found) == swap_fee,
               inspect({protocol_fee, lp_fee})

        assert found <= lp_fee, inspect({protocol_fee, lp_fee})
        assert_smallest_inverse(protocol_fee, swap_fee, found)
      end
    end

    test "every swap fee from the protocol fee to 1,000,000 pips has an LP fee" do
      for {protocol_fee, offset} <- draws({4, 5, 6}, 3_000, 1_000, 1_000_000) do
        swap_fee = min(protocol_fee + offset, 1_000_000)
        assert {:ok, lp_fee} = ProtocolFee.lp_fee_for_swap_fee(protocol_fee, swap_fee)
        assert_smallest_inverse(protocol_fee, swap_fee, lp_fee)
      end
    end

    test "boundaries: LP fees 0 and 1,000,000" do
      for protocol_fee <- [0, 1, 500, 999, 1_000, 0xFFF] do
        # An LP fee of zero gives the protocol fee.
        assert ProtocolFee.lp_fee_for_swap_fee(protocol_fee, protocol_fee) == {:ok, 0}

        # An LP fee of 1,000,000 gives 1,000,000, and so may a smaller one.
        assert ProtocolFee.calculate_swap_fee(protocol_fee, 1_000_000) == 1_000_000
        assert {:ok, lp_fee} = ProtocolFee.lp_fee_for_swap_fee(protocol_fee, 1_000_000)
        assert_smallest_inverse(protocol_fee, 1_000_000, lp_fee)
      end

      assert ProtocolFee.lp_fee_for_swap_fee(0, 1_000_000) == {:ok, 1_000_000}
      assert ProtocolFee.lp_fee_for_swap_fee(1_000, 1_000_000) == {:ok, 999_999}
      assert ProtocolFee.lp_fee_for_swap_fee(1_000, 999_999) == {:ok, 999_998}
    end

    test "a zero protocol fee: the LP fee is the swap fee" do
      for swap_fee <- [0, 1, 2, 100, 3_000, 500_000, 999_999, 1_000_000] do
        assert ProtocolFee.lp_fee_for_swap_fee(0, swap_fee) == {:ok, swap_fee}
      end

      for {_zero, swap_fee} <- draws({7, 8, 9}, 1_000, 0, 1_000_000) do
        assert ProtocolFee.lp_fee_for_swap_fee(0, swap_fee) == {:ok, swap_fee}
      end
    end

    test "ties resolve to the smallest LP fee" do
      assert ProtocolFee.calculate_swap_fee(1_000, 2_999) == 3_997
      assert ProtocolFee.calculate_swap_fee(1_000, 3_000) == 3_997
      assert ProtocolFee.lp_fee_for_swap_fee(1_000, 3_997) == {:ok, 2_999}
    end

    test "no LP fee for a swap fee below the protocol fee or above 1,000,000 pips" do
      for {protocol_fee, swap_fee} <- [
            {1, 0},
            {1_000, 0},
            {1_000, 999},
            {0xFFF, 0xFFE},
            {0, 1_000_001},
            {1_000, 1_000_001},
            {1_000, 0x800000},
            {0, -1}
          ] do
        assert ProtocolFee.lp_fee_for_swap_fee(protocol_fee, swap_fee) == {:error, :no_lp_fee},
               inspect({protocol_fee, swap_fee})
      end
    end

    test "no LP fee for arguments that are not non-negative integers" do
      for {protocol_fee, swap_fee} <- [{-1, 3_000}, {nil, 3_000}, {1_000, "3997"}, {1_000, nil}] do
        assert ProtocolFee.lp_fee_for_swap_fee(protocol_fee, swap_fee) == {:error, :no_lp_fee}
      end
    end
  end

  # `count` fixed-seed draws of `{a, b}`, `a` in `0..a_max` and `b` in `0..b_max`.
  defp draws(seed, count, a_max, b_max) do
    {pairs, _state} =
      Enum.map_reduce(1..count, :rand.seed_s(:exsss, seed), fn _i, state ->
        {a, state} = :rand.uniform_s(a_max + 1, state)
        {b, state} = :rand.uniform_s(b_max + 1, state)
        {{a - 1, b - 1}, state}
      end)

    pairs
  end

  # `lp_fee` gives `swap_fee`, and no smaller LP fee does.
  defp assert_smallest_inverse(protocol_fee, swap_fee, lp_fee) do
    assert ProtocolFee.calculate_swap_fee(protocol_fee, lp_fee) == swap_fee
    assert lp_fee in 0..1_000_000
    assert lp_fee == 0 or ProtocolFee.calculate_swap_fee(protocol_fee, lp_fee - 1) < swap_fee
  end
end
