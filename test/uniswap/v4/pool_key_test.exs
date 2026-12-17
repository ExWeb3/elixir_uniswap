defmodule Uniswap.V4.PoolKeyTest do
  use ExUnit.Case

  alias Uniswap.V4.PoolKey

  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @native "0x0000000000000000000000000000000000000000"

  describe "new/5" do
    test "sorts currencies numerically by address" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60)
      # USDC (0xA0..) < WETH (0xC0..)
      assert pk.currency_0 == @usdc
      assert pk.currency_1 == @weth

      # order of arguments does not matter
      {:ok, pk2} = PoolKey.new(@weth, @usdc, 3000, 60)
      assert pk2.currency_0 == @usdc
      assert pk2.currency_1 == @weth
    end

    test "native currency (zero address) always sorts as currency_0" do
      {:ok, pk} = PoolKey.new(@usdc, @native, 500, 10)
      assert pk.currency_0 == @native
      assert pk.currency_1 == @usdc
    end

    test "defaults hooks to the zero address" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60)
      assert pk.hooks == @native
    end

    test "accepts the dynamic-fee flag" do
      assert {:ok, %PoolKey{fee: 0x800000}} =
               PoolKey.new(@usdc, @weth, 0x800000, 60)
    end

    test "rejects equal currencies (case-insensitive)" do
      assert {:error, :currencies_equal} =
               PoolKey.new(@usdc, String.downcase(@usdc), 3000, 60)
    end

    test "rejects an out-of-range static fee" do
      assert {:error, :invalid_fee} = PoolKey.new(@usdc, @weth, 1_000_001, 60)
    end

    test "rejects an out-of-range tick spacing" do
      assert {:error, :invalid_tick_spacing} = PoolKey.new(@usdc, @weth, 3000, 0)
      assert {:error, :invalid_tick_spacing} = PoolKey.new(@usdc, @weth, 3000, 32_768)
    end
  end

  describe "pool_id/1" do
    test "matches the canonical on-chain PoolId for the ETH/USDC 0.05% pool" do
      # Verified against mainnet StateView.getSlot0 (returns a live price for
      # this id). currency0 = native ETH, currency1 = USDC, fee 500, spacing 10,
      # hookless.
      {:ok, pk} = PoolKey.new(@native, @usdc, 500, 10)

      assert Ethers.Utils.hex_encode(PoolKey.pool_id(pk)) ==
               "0x21c67e77068de97969ba93d4aab21826d33ca12bb9f565d8496e8fda8a82ca27"
    end

    test "produces a 32-byte binary" do
      {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60)
      assert byte_size(PoolKey.pool_id(pk)) == 32
    end

    test "is stable regardless of currency argument order" do
      {:ok, a} = PoolKey.new(@usdc, @weth, 3000, 60)
      {:ok, b} = PoolKey.new(@weth, @usdc, 3000, 60)
      assert PoolKey.pool_id(a) == PoolKey.pool_id(b)
    end
  end

  describe "to_tuple/1" do
    test "returns the 5-tuple in canonical field order" do
      {:ok, pk} = PoolKey.new(@native, @usdc, 500, 10)
      assert PoolKey.to_tuple(pk) == {@native, @usdc, 500, 10, @native}
    end
  end

  describe "native_currency?/1" do
    test "recognizes the zero address in any casing" do
      assert PoolKey.native_currency?(@native)
      refute PoolKey.native_currency?(@usdc)
    end
  end
end
