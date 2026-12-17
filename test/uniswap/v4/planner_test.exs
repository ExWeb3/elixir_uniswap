defmodule Uniswap.V4.PlannerTest do
  use ExUnit.Case

  alias Uniswap.V4.Planner
  alias Uniswap.V4.PoolKey

  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @owner "0x1111111111111111111111111111111111111111"
  @recipient "0x2222222222222222222222222222222222222222"

  @pool_key_type {:tuple, [:address, :address, {:uint, 24}, {:int, 24}, :address]}

  defp pool_key do
    {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60)
    pk
  end

  # USDC (0xA0..) sorts before WETH (0xC0..)
  defp c0, do: bin(@usdc)
  defp c1, do: bin(@weth)

  defp bin(hex), do: Ethers.Utils.hex_decode!(hex)

  defp decode(binary, types), do: ABI.TypeDecoder.decode(binary, types)

  describe "mint/7" do
    test "actions are MINT_POSITION then SETTLE_PAIR" do
      {actions, params} = Planner.mint(pool_key(), -600, 600, 1_000_000, 111, 222, @owner)
      assert actions == <<0x02, 0x0D>>
      assert length(params) == 2
    end

    test "MINT_POSITION params round-trip to the documented tuple" do
      {_actions, [mint_params, settle_params]} =
        Planner.mint(pool_key(), -600, 600, 1_000_000, 111, 222, @owner)

      assert [pk, tick_lower, tick_upper, liquidity, amount_0_max, amount_1_max, owner, hook] =
               decode(
                 mint_params,
                 [
                   @pool_key_type,
                   {:int, 24},
                   {:int, 24},
                   {:uint, 256},
                   {:uint, 128},
                   {:uint, 128},
                   :address,
                   :bytes
                 ]
               )

      assert pk == {c0(), c1(), 3000, 60, bin(PoolKey.native_currency())}
      assert tick_lower == -600
      assert tick_upper == 600
      assert liquidity == 1_000_000
      assert amount_0_max == 111
      assert amount_1_max == 222
      assert owner == bin(@owner)
      assert hook == ""

      # SETTLE_PAIR settles currency0, currency1 (sorted order)
      assert [s0, s1] = decode(settle_params, [:address, :address])
      assert {s0, s1} == {c0(), c1()}
    end

    test "native pool appends a SWEEP refunding leftover ETH to MSG_SENDER" do
      {:ok, native_pk} = PoolKey.new(PoolKey.native_currency(), @usdc, 3000, 60)

      {actions, params} = Planner.mint(native_pk, -600, 600, 1_000_000, 111, 222, @owner)

      # MINT_POSITION, SETTLE_PAIR, SWEEP
      assert actions == <<0x02, 0x0D, 0x14>>
      assert [_mint, _settle, sweep_params] = params

      assert [currency, recipient] = decode(sweep_params, [:address, :address])
      assert currency == bin(PoolKey.native_currency())
      # ActionConstants.MSG_SENDER
      assert recipient == bin("0x0000000000000000000000000000000000000001")
    end
  end

  describe "increase/6" do
    test "INCREASE_LIQUIDITY then two CLOSE_CURRENCY, params round-trip" do
      {actions, [incr, close0, close1]} =
        Planner.increase(@usdc, @weth, 42, 5_000, 100, 200)

      assert actions == <<0x00, 0x12, 0x12>>

      assert [42, 5_000, 100, 200, ""] ==
               decode(incr, [{:uint, 256}, {:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes])

      assert [c0()] == decode(close0, [:address])
      assert [c1()] == decode(close1, [:address])
    end
  end

  describe "decrease/7 and collect/4" do
    test "DECREASE_LIQUIDITY then TAKE_PAIR" do
      {actions, [decr, take]} =
        Planner.decrease(@usdc, @weth, 7, 3_000, 10, 20, @recipient)

      assert actions == <<0x01, 0x11>>

      assert [7, 3_000, 10, 20, ""] ==
               decode(decr, [{:uint, 256}, {:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes])

      assert [c0(), c1(), bin(@recipient)] == decode(take, [:address, :address, :address])
    end

    test "collect is a zero-liquidity, zero-min decrease" do
      {actions, [decr, _take]} = Planner.collect(@usdc, @weth, 7, @recipient)
      assert actions == <<0x01, 0x11>>

      assert [7, 0, 0, 0, ""] ==
               decode(decr, [{:uint, 256}, {:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes])
    end
  end

  describe "burn/6" do
    test "BURN_POSITION then TAKE_PAIR" do
      {actions, [burn, take]} = Planner.burn(@usdc, @weth, 9, 1, 2, @recipient)
      assert actions == <<0x03, 0x11>>
      assert [9, 1, 2, ""] == decode(burn, [{:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes])
      assert [c0(), c1(), bin(@recipient)] == decode(take, [:address, :address, :address])
    end
  end

  describe "swap_exact_in_single/4,5" do
    test "SWAP_EXACT_IN_SINGLE, SETTLE_ALL(input), TAKE_ALL(output), zero_for_one" do
      {actions, [swap, settle, take]} =
        Planner.swap_exact_in_single(pool_key(), true, 1_000, 950)

      assert actions == <<0x06, 0x0C, 0x0F>>

      assert [{pk, zero_for_one, amount_in, amount_out_min, ""}] =
               decode(swap, [
                 {:tuple, [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, :bytes]}
               ])

      assert pk == {c0(), c1(), 3000, 60, bin(PoolKey.native_currency())}
      assert zero_for_one == true
      assert amount_in == 1_000
      assert amount_out_min == 950

      # zero_for_one: input = currency_0, output = currency_1
      assert [c0(), 1_000] == decode(settle, [:address, {:uint, 256}])
      assert [c1(), 950] == decode(take, [:address, {:uint, 256}])
    end

    test "one_for_zero swaps the settle/take currencies" do
      {_actions, [_swap, settle, take]} =
        Planner.swap_exact_in_single(pool_key(), false, 1_000, 950)

      assert [c1(), 1_000] == decode(settle, [:address, {:uint, 256}])
      assert [c0(), 950] == decode(take, [:address, {:uint, 256}])
    end

    test "recipient: ends with TAKE(output, recipient, OPEN_DELTA) instead of TAKE_ALL" do
      {actions, [swap, settle, take]} =
        Planner.swap_exact_in_single(pool_key(), true, 1_000, 950, recipient: @recipient)

      # SWAP_EXACT_IN_SINGLE, SETTLE_ALL, TAKE
      assert actions == <<0x06, 0x0C, 0x0E>>

      # The swap still carries amountOutMinimum, which V4Router enforces itself.
      assert [{_pk, true, 1_000, 950, ""}] =
               decode(swap, [
                 {:tuple, [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, :bytes]}
               ])

      assert [c0(), 1_000] == decode(settle, [:address, {:uint, 256}])
      # amount 0 = ActionConstants.OPEN_DELTA (take the full credit)
      assert [c1(), bin(@recipient), 0] == decode(take, [:address, :address, {:uint, 256}])
    end

    test "an explicit empty opts list keeps the TAKE_ALL encoding" do
      assert Planner.swap_exact_in_single(pool_key(), true, 1_000, 950, []) ==
               Planner.swap_exact_in_single(pool_key(), true, 1_000, 950)
    end
  end

  describe "swap_exact_out_single/4,5" do
    test "SWAP_EXACT_OUT_SINGLE with input max settled and exact output taken" do
      {actions, [swap, settle, take]} =
        Planner.swap_exact_out_single(pool_key(), true, 1_000, 1_100)

      assert actions == <<0x08, 0x0C, 0x0F>>

      assert [{_pk, true, amount_out, amount_in_max, ""}] =
               decode(swap, [
                 {:tuple, [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, :bytes]}
               ])

      assert amount_out == 1_000
      assert amount_in_max == 1_100

      assert [c0(), 1_100] == decode(settle, [:address, {:uint, 256}])
      assert [c1(), 1_000] == decode(take, [:address, {:uint, 256}])
    end

    test "recipient: ends with TAKE(output, recipient, amount_out)" do
      {actions, [swap, settle, take]} =
        Planner.swap_exact_out_single(pool_key(), false, 1_000, 1_100, recipient: @recipient)

      # SWAP_EXACT_OUT_SINGLE, SETTLE_ALL, TAKE
      assert actions == <<0x08, 0x0C, 0x0E>>

      assert [{_pk, false, 1_000, 1_100, ""}] =
               decode(swap, [
                 {:tuple, [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, :bytes]}
               ])

      # one_for_zero: input = currency_1, output = currency_0
      assert [c1(), 1_100] == decode(settle, [:address, {:uint, 256}])
      # The exact output amount (not OPEN_DELTA) keeps the exact-out guarantee.
      assert [c0(), bin(@recipient), 1_000] ==
               decode(take, [:address, :address, {:uint, 256}])
    end
  end

  describe "encode_unlock_data/1 and universal_router_execute/2,3" do
    test "encode_unlock_data round-trips (bytes actions, bytes[] params)" do
      plan = Planner.mint(pool_key(), -600, 600, 1_000_000, 111, 222, @owner)
      blob = Planner.encode_unlock_data(plan)

      {actions, params} = plan
      assert [actions, params] == decode(blob, [:bytes, {:array, :bytes}])
    end

    test "v4_swap_command is 0x10" do
      assert Planner.v4_swap_command() == <<0x10>>
    end

    test "universal_router_execute wraps the swap blob under V4_SWAP" do
      plan = Planner.swap_exact_in_single(pool_key(), true, 1_000, 950)
      {commands, inputs, deadline} = Planner.universal_router_execute(plan, 1_234)

      assert commands == <<0x10>>
      assert inputs == [Planner.encode_unlock_data(plan)]
      assert deadline == 1_234
    end

    test "refund_native: false is the plain V4_SWAP encoding" do
      plan = Planner.swap_exact_in_single(pool_key(), true, 1_000, 950)

      assert Planner.universal_router_execute(plan, 1_234, refund_native: false) ==
               Planner.universal_router_execute(plan, 1_234)
    end

    test "refund_native: true appends a SWEEP of native ETH to MSG_SENDER" do
      {:ok, native_pk} = PoolKey.new(PoolKey.native_currency(), @usdc, 3000, 60)
      plan = Planner.swap_exact_out_single(native_pk, true, 1_000, 1_100)

      {commands, [swap_input, sweep_input], deadline} =
        Planner.universal_router_execute(plan, 1_234, refund_native: true)

      # V4_SWAP, SWEEP (Commands.SWEEP = 0x04)
      assert commands == <<0x10, 0x04>>
      assert swap_input == Planner.encode_unlock_data(plan)
      assert deadline == 1_234

      # abi.encode(address token, address recipient, uint256 amountMin):
      # Constants.ETH = address(0), ActionConstants.MSG_SENDER = address(1)
      assert [token, recipient, amount_min] =
               decode(sweep_input, [:address, :address, {:uint, 256}])

      assert token == bin(PoolKey.native_currency())
      assert recipient == bin("0x0000000000000000000000000000000000000001")
      assert amount_min == 0
    end
  end
end
