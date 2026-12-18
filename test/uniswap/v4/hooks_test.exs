defmodule Uniswap.V4.HooksTest do
  use ExUnit.Case
  doctest Uniswap.V4.Hooks

  import Bitwise

  alias Uniswap.V4.Hooks
  alias Uniswap.V4.PoolKey

  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @native "0x0000000000000000000000000000000000000000"

  # v4-core `Hooks.sol`: each permission's flag is `1 << bit`.
  @bits [
    before_initialize: 13,
    after_initialize: 12,
    before_add_liquidity: 11,
    after_add_liquidity: 10,
    before_remove_liquidity: 9,
    after_remove_liquidity: 8,
    before_swap: 7,
    after_swap: 6,
    before_donate: 5,
    after_donate: 4,
    before_swap_returns_delta: 3,
    after_swap_returns_delta: 2,
    after_add_liquidity_returns_delta: 1,
    after_remove_liquidity_returns_delta: 0
  ]

  # `Hooks.ALL_HOOK_MASK`: the low 14 bits.
  @all_hook_mask (1 <<< 14) - 1
  @dynamic_fee 0x800000

  @not_addresses [
    "",
    "0x",
    "0x80",
    # 39 and 41 hex digits
    "0x" <> String.duplicate("0", 39),
    "0x" <> String.duplicate("0", 41),
    # 40 digits, not hex
    "0x" <> String.duplicate("z", 40),
    # 21 bytes
    <<0::168>>,
    nil,
    0x80
  ]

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

  describe "has_permission?/2" do
    test "an address with one flag has that permission and no other" do
      for {permission, bit} <- @bits, {other, _bit} <- @bits do
        assert Hooks.has_permission?(hook(1 <<< bit), other) == (other == permission),
               "flag #{permission}, checking #{other}"
      end
    end

    test "an address with all 14 flags has every permission; the zero address none" do
      for {permission, _bit} <- @bits do
        assert Hooks.has_permission?(hook(@all_hook_mask), permission)
        refute Hooks.has_permission?(@native, permission)
      end
    end

    test "only the low 14 bits count" do
      high_bits = "0xffffffffffffffffffffffffffffffffffffc000"
      assert Hooks.decode_permissions(high_bits) == {:ok, MapSet.new()}

      for {permission, _bit} <- @bits do
        refute Hooks.has_permission?(high_bits, permission)
      end

      assert Hooks.has_permission?("0xabcdef0123456789abcdef0123456789abcd0080", :before_swap)
    end

    test "takes an address in any case, with or without its prefix, or as 20 bytes" do
      lower = "0xabcdef0123456789abcdef0123456789abcd2080"
      "0x" <> digits = lower

      forms = [
        lower,
        "0X" <> String.upcase(digits),
        digits,
        Ethers.Utils.to_checksum_address(lower),
        Ethers.Utils.hex_decode!(lower)
      ]

      for address <- forms do
        assert Hooks.has_permission?(address, :before_initialize), inspect(address)
        assert Hooks.has_permission?(address, :before_swap), inspect(address)
        refute Hooks.has_permission?(address, :after_swap), inspect(address)
      end
    end

    test "false for a value that is not an address, or not a permission" do
      for value <- @not_addresses do
        refute Hooks.has_permission?(value, :before_swap), inspect(value)
      end

      refute Hooks.has_permission?(hook(@all_hook_mask), :before_everything)
      refute Hooks.has_permission?(hook(@all_hook_mask), 7)
    end
  end

  describe "swap_returns_delta?/1 and liquidity_returns_delta?/1" do
    test "each flag alone: the swap helper sees bits 3 and 2, the liquidity one bits 1 and 0" do
      for {permission, bit} <- @bits do
        address = hook(1 <<< bit)
        assert Hooks.swap_returns_delta?(address) == bit in [3, 2], "#{permission}"
        assert Hooks.liquidity_returns_delta?(address) == bit in [1, 0], "#{permission}"
      end
    end

    test "combined flags" do
      assert Hooks.swap_returns_delta?(hook(0b1100))
      refute Hooks.liquidity_returns_delta?(hook(0b1100))

      refute Hooks.swap_returns_delta?(hook(0b0011))
      assert Hooks.liquidity_returns_delta?(hook(0b0011))

      assert Hooks.swap_returns_delta?(hook(@all_hook_mask))
      assert Hooks.liquidity_returns_delta?(hook(@all_hook_mask))

      # Every callback flag, no returns-delta flag.
      refute Hooks.swap_returns_delta?(hook(0x3FF0))
      refute Hooks.liquidity_returns_delta?(hook(0x3FF0))

      refute Hooks.swap_returns_delta?(@native)
      refute Hooks.liquidity_returns_delta?(@native)
    end

    test "takes the 20 bytes of an address" do
      assert Hooks.swap_returns_delta?(<<0x88::160>>)
      assert Hooks.liquidity_returns_delta?(<<0x401::160>>)
    end

    test "false for a value that is not an address" do
      for value <- @not_addresses do
        refute Hooks.swap_returns_delta?(value), inspect(value)
        refute Hooks.liquidity_returns_delta?(value), inspect(value)
      end
    end
  end

  describe "decode_permissions/1" do
    test "decodes what permissions/1 decodes" do
      for bits <- [0, 0x2400, 0b1111, 1 <<< 7, @all_hook_mask, 0xC000 ||| 0x0080] do
        address = hook(bits)
        assert Hooks.decode_permissions(address) == {:ok, Hooks.permissions(address)}
      end

      assert Hooks.decode_permissions(@native) == {:ok, MapSet.new()}
    end

    test "takes the 20 bytes of an address" do
      assert Hooks.decode_permissions(<<0x2400::160>>) ==
               {:ok, MapSet.new([:before_initialize, :after_add_liquidity])}
    end

    test "an error for a value that is not an address, where permissions/1 raises" do
      for value <- @not_addresses do
        assert Hooks.decode_permissions(value) == {:error, :invalid_address}, inspect(value)
      end

      assert_raise ArgumentError, fn -> Hooks.permissions("0x" <> String.duplicate("z", 40)) end
    end
  end

  describe "valid_hook_address?/2 (v4-core Hooks.t.sol)" do
    test "valid with any one callback flag, or several, and a static fee" do
      for bits <- [0x2000, 0x1000, 0x800, 0x400, 0x200, 0x100, 0x80, 0x40, 0x20, 0x10] do
        assert Hooks.valid_hook_address?(hook(bits), 3_000), Integer.to_string(bits, 16)
      end

      assert Hooks.valid_hook_address?("0xF00040A85D5Af5BF1d1762f925BdAddc42013C00", 3_000)
    end

    test "the zero address is valid with a static fee" do
      assert Hooks.valid_hook_address?(@native, 3_000)
      assert Hooks.valid_hook_address?(@native, 0)
      assert Hooks.valid_hook_address?(@native, 1_000_000)
    end

    test "the zero address is invalid with the dynamic fee" do
      refute Hooks.valid_hook_address?(@native, @dynamic_fee)
    end

    test "an address with no flags is valid with the dynamic fee" do
      assert Hooks.valid_hook_address?("0x1000000000000000000000000000000000000000", @dynamic_fee)
    end

    test "an address with no flags is invalid without the dynamic fee" do
      addresses = [
        "0x1000000000000000000000000000000000000000",
        "0x0001000000000000000000000000000000004000",
        "0x003840A85D5AF5bf1D1762F925BDaDdc42010000"
      ]

      for address <- addresses do
        assert Hooks.decode_permissions(address) == {:ok, MapSet.new()}
        refute Hooks.valid_hook_address?(address, 3_000), address
      end

      # Not dynamic: another bit of the fee is set.
      refute Hooks.valid_hook_address?(
               "0x1000000000000000000000000000000000000000",
               @dynamic_fee ||| 3_000
             )
    end

    test "a returns-delta flag without its callback flag is invalid" do
      {addresses, _state} =
        Enum.map_reduce(1..200, :rand.seed_s(:exsss, {14, 13, 12}), fn _i, state ->
          {bytes, state} = :rand.bytes_s(20, state)
          {:binary.decode_unsigned(bytes) &&& bnot(@all_hook_mask), state}
        end)

      for address <- addresses, delta_bit <- [3, 2, 1, 0], fee <- [3_000, @dynamic_fee] do
        refute Hooks.valid_hook_address?(hook(address ||| 1 <<< delta_bit), fee),
               "#{Integer.to_string(address, 16)} bit #{delta_bit} fee #{fee}"
      end
    end
  end

  describe "valid_hook_address?/2" do
    test "a returns-delta flag with its own callback flag is valid" do
      # before_swap + before_swap_returns_delta, after_swap + after_swap_returns_delta,
      # after_add_liquidity + its delta, after_remove_liquidity + its delta.
      for bits <- [0x88, 0x44, 0x402, 0x101, 0x88 ||| 0x44, @all_hook_mask],
          fee <- [3_000, @dynamic_fee] do
        assert Hooks.valid_hook_address?(hook(bits), fee), Integer.to_string(bits, 16)
      end
    end

    test "a returns-delta flag with only another callback's flag is invalid" do
      for bits <- [
            # before_swap_returns_delta with after_swap
            0x48,
            # after_swap_returns_delta with before_swap
            0x84,
            # after_add_liquidity_returns_delta with before_add_liquidity, after_remove_liquidity
            0x802,
            0x102,
            # after_remove_liquidity_returns_delta with after_add_liquidity, before_remove_liquidity
            0x401,
            0x201,
            # all four deltas, every callback but after_remove_liquidity
            @all_hook_mask &&& bnot(1 <<< 8)
          ] do
        refute Hooks.valid_hook_address?(hook(bits), 3_000), Integer.to_string(bits, 16)
      end
    end

    test "takes an address in any case, with or without its prefix, or as 20 bytes" do
      for address <- [
            "0X" <> String.duplicate("0", 38) <> "C0",
            String.duplicate("0", 38) <> "c0",
            <<0xC0::160>>
          ] do
        assert Hooks.valid_hook_address?(address, 3_000), inspect(address)
      end

      assert Hooks.valid_hook_address?(<<0::160>>, 3_000)
      refute Hooks.valid_hook_address?(<<0::160>>, @dynamic_fee)
    end

    test "false for a value that is not an address, or a fee that is not a uint24" do
      for value <- @not_addresses do
        refute Hooks.valid_hook_address?(value, 3_000), inspect(value)
      end

      for fee <- [-1, 1 <<< 24, @dynamic_fee <<< 1, nil, "3000"] do
        refute Hooks.valid_hook_address?(hook(0x80), fee), inspect(fee)
      end
    end
  end
end
