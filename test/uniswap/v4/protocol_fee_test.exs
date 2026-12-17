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
end
