defmodule Uniswap.V4.HooksTest do
  use ExUnit.Case

  alias Uniswap.V4.Hooks
  alias Uniswap.V4.PoolKey

  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @native "0x0000000000000000000000000000000000000000"

  # Build a hook address whose low bits equal `bits`.
  defp hook(bits) do
    "0x" <> String.pad_leading(Integer.to_string(bits, 16), 40, "0")
  end

  describe "permissions/1" do
    test "the zero address (hookless) has no permissions" do
      assert MapSet.equal?(Hooks.permissions(@native), MapSet.new())
    end

    test "decodes individual flag bits" do
      # bit 13 = before_initialize, bit 10 = after_add_liquidity
      assert MapSet.equal?(
               Hooks.permissions(hook(0x2400)),
               MapSet.new([:before_initialize, :after_add_liquidity])
             )
    end

    test "decodes the four returns-delta flags (bits 0..3)" do
      assert MapSet.equal?(
               Hooks.permissions(hook(0b1111)),
               MapSet.new([
                 :before_swap_returns_delta,
                 :after_swap_returns_delta,
                 :after_add_liquidity_returns_delta,
                 :after_remove_liquidity_returns_delta
               ])
             )
    end

    test "ignores bits above the 14-bit hook mask" do
      # Only low 14 bits count; the high bits of a real hook address are noise.
      assert MapSet.equal?(
               Hooks.permissions("0xabcdef0123456789abcdef0123456789abcd0080"),
               MapSet.new([:before_swap])
             )
    end
  end

  describe "returns_delta?/1" do
    test "true when any of bits 0..3 is set" do
      assert Hooks.returns_delta?(hook(0x8))
      assert Hooks.returns_delta?(hook(0x1))
    end

    test "false when no returns-delta bit is set" do
      refute Hooks.returns_delta?(hook(0x2400))
      refute Hooks.returns_delta?(@native)
    end
  end

  describe "simulation_safe?/1" do
    test "hookless static-fee pool is safe" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60)
      assert Hooks.simulation_safe?(pk)
    end

    test "a non-delta hook (only before/after callbacks) is safe" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60, hook(0x2400))
      assert Hooks.simulation_safe?(pk)
    end

    test "a returns-delta hook is not safe" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60, hook(0x8))
      refute Hooks.simulation_safe?(pk)
    end

    test "a dynamic-fee pool is not safe even when hookless" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 0x800000, 60)
      refute Hooks.simulation_safe?(pk)
    end
  end
end
