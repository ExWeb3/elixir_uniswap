defmodule Uniswap.Pool.StateTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Pool.State

  alias Uniswap.Pool.State

  describe "new/3" do
    test "applies the V3 factory's limits" do
      assert {:ok, %State{version: :v3, fee: 999_999}} = State.new(:v3, 16_383, 999_999)
      assert State.new(:v3, 60, 1_000_000) == {:error, :invalid_fee}
      assert State.new(:v3, 16_384, 3_000) == {:error, :invalid_tick_spacing}
      assert State.new(:v3, 60, 0x800000) == {:error, :invalid_fee}
    end

    test "applies the V4 PoolManager's limits" do
      assert {:ok, %State{version: :v4, fee: 1_000_000}} = State.new(:v4, 32_767, 1_000_000)
      assert {:ok, state} = State.new(:v4, 1, 0x800000)
      assert State.dynamic_fee?(state)
      assert State.new(:v4, 32_768, 3_000) == {:error, :invalid_tick_spacing}
      assert State.new(:v4, 60, 1_000_001) == {:error, :invalid_fee}
    end

    test "starts uninitialized with no ticks" do
      {:ok, state} = State.new(:v4, 60, 3_000)
      refute State.initialized?(state)
      refute State.dynamic_fee?(state)

      assert {state.ticks, state.tick_bitmap, State.fee_growth_globals(state)} ==
               {%{}, %{}, {0, 0}}
    end
  end

  describe "protocol fee packing" do
    test "round-trips each version's slot0 encoding" do
      for {version, packed} <- [v3: 0, v3: 0x54, v3: 0xA4, v4: 0, v4: 0x3E8_1F4, v4: 0x001_3E8] do
        {:ok, state} = State.new(version, 60, 3_000)
        {:ok, fees} = State.unpack_protocol_fee(version, packed)
        assert State.packed_protocol_fee(%{state | protocol_fee: fees}) == packed
      end
    end
  end
end
