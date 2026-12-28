defmodule Uniswap.V4.PlannerTest do
  use ExUnit.Case, async: true
  doctest Uniswap.V4.Planner

  alias Uniswap.V4.Planner
  alias Uniswap.V4.PoolKey

  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @owner "0x1111111111111111111111111111111111111111"
  @recipient "0x2222222222222222222222222222222222222222"

  @pool_key_type {:tuple, [:address, :address, {:uint, 24}, {:int, 24}, :address]}

  # v4-periphery 545a5d2 (pinned by universal-router 2.1.2) `IV4Router`:
  # ExactInputSingleParams {PoolKey poolKey; bool zeroForOne; uint128 amountIn;
  # uint128 amountOutMinimum; uint256 minHopPriceX36; bytes hookData;} and
  # ExactOutputSingleParams {...; uint128 amountOut; uint128 amountInMaximum;
  # uint256 minHopPriceX36; bytes hookData;}.
  @swap_single_type {:tuple,
                     [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, {:uint, 256}, :bytes]}

  # universal-router 2.1.2 `Dispatcher`, V3_SWAP_EXACT_IN / V3_SWAP_EXACT_OUT:
  # abi.decode(inputs, (address, uint256, uint256, bytes, bool, uint256[])).
  @v3_swap_types [:address, {:uint, 256}, {:uint, 256}, :bytes, :bool, {:array, {:uint, 256}}]

  defp pool_key do
    {:ok, pk} = PoolKey.new(@usdc, @weth, 3000, 60)
    pk
  end

  # USDC (0xA0..) sorts before WETH (0xC0..)
  defp c0, do: bin(@usdc)
  defp c1, do: bin(@weth)

  defp bin(hex), do: Ethers.Utils.hex_decode!(hex)

  defp decode(binary, types), do: ABI.TypeDecoder.decode(binary, types)

  @msg_sender "0x0000000000000000000000000000000000000001"

  defp word(value), do: <<value::unsigned-256>>
  defp address_word(address), do: <<0::96, bin(address)::binary>>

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

      assert [{pk, zero_for_one, amount_in, amount_out_min, 0, ""}] =
               decode(swap, [@swap_single_type])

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
      assert [{_pk, true, 1_000, 950, 0, ""}] =
               decode(swap, [@swap_single_type])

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

      assert [{_pk, true, amount_out, amount_in_max, 0, ""}] =
               decode(swap, [@swap_single_type])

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

      assert [{_pk, false, 1_000, 1_100, 0, ""}] =
               decode(swap, [@swap_single_type])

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

  # Golden encodings for Universal Router 2.1.2. The expected bytes are built
  # from the Solidity layouts above, independently of the planner: word by word
  # where the layout is spelled out, else through ABI.TypeEncoder with the
  # hand-written types.
  describe "Universal Router 2.1.2 golden encodings" do
    test "SWAP_EXACT_IN_SINGLE params, word by word" do
      {_actions, [swap, _settle, _take]} =
        Planner.swap_exact_in_single(pool_key(), true, 1_000, 950, min_hop_price_x36: 7)

      expected =
        Enum.join([
          # abi.encode(struct): offset of the dynamic tuple
          word(0x20),
          # poolKey: currency0, currency1, fee, tickSpacing, hooks
          address_word(@usdc),
          address_word(@weth),
          word(3000),
          word(60),
          word(0),
          # zeroForOne, amountIn, amountOutMinimum, minHopPriceX36
          word(1),
          word(1_000),
          word(950),
          word(7),
          # hookData: offset from the tuple start (10 head words), then length 0
          word(10 * 32),
          word(0)
        ])

      assert swap == expected
    end

    test "SWAP_EXACT_OUT_SINGLE params match the hand-written ExactOutputSingleParams type" do
      {_actions, [swap, _settle, _take]} =
        Planner.swap_exact_out_single(pool_key(), false, 1_000, 1_100,
          min_hop_price_x36: 10 ** 36
        )

      pk = {c0(), c1(), 3000, 60, bin(PoolKey.native_currency())}

      assert swap ==
               ABI.TypeEncoder.encode(
                 [{pk, false, 1_000, 1_100, 10 ** 36, ""}],
                 [@swap_single_type]
               )
    end

    test "min_hop_price_x36 defaults to 0, no limit" do
      {_actions, [swap, _settle, _take]} = Planner.swap_exact_in_single(pool_key(), true, 1, 0)
      pk = {c0(), c1(), 3000, 60, bin(PoolKey.native_currency())}

      assert swap == ABI.TypeEncoder.encode([{pk, true, 1, 0, 0, ""}], [@swap_single_type])
    end

    test "V3_SWAP_EXACT_IN input, word by word" do
      path = Planner.v3_path([@weth, @usdc], [500])

      {command, input} =
        Planner.v3_swap_exact_in(path, 10 ** 18, 2_000_000_000,
          recipient: @recipient,
          min_hop_prices_x36: [2_000 * 10 ** 24]
        )

      assert command == 0x00

      expected =
        Enum.join([
          # recipient, amountIn, amountOutMin
          address_word(@recipient),
          word(10 ** 18),
          word(2_000_000_000),
          # path offset (6 head words), payerIsUser, minHopPriceX36 offset
          word(6 * 32),
          word(1),
          word(6 * 32 + 32 + 64),
          # path: length 43, then 43 bytes padded to 64
          word(43),
          bin(@weth) <> <<500::24>> <> bin(@usdc) <> <<0::size(21 * 8)>>,
          # minHopPriceX36: length 1, then the entry
          word(1),
          word(2_000 * 10 ** 24)
        ])

      assert input == expected
    end

    test "V3_SWAP_EXACT_OUT input matches the hand-written type, with the defaults" do
      # Exact output: the path runs from the output token to the input token.
      path = Planner.v3_path([@usdc, @weth], [3000])
      {command, input} = Planner.v3_swap_exact_out(path, 1_000_000, 10 ** 15)

      assert command == 0x01

      assert input ==
               ABI.TypeEncoder.encode(
                 [bin(@msg_sender), 1_000_000, 10 ** 15, path, true, []],
                 @v3_swap_types
               )
    end

    test "V3 options: payer_is_user false and a per-hop limit per pool" do
      path = Planner.v3_path([@weth, @usdc, @owner], [500, 100])

      {0x00, input} =
        Planner.v3_swap_exact_in(path, 5, 1, payer_is_user: false, min_hop_prices_x36: [1, 2])

      assert [recipient, 5, 1, ^path, false, [1, 2]] = decode(input, @v3_swap_types)
      assert recipient == bin(@msg_sender)
    end
  end

  describe "wrap_eth/2 and unwrap_weth/2" do
    test "WRAP_ETH: the recipient and the amount, the router by default" do
      assert Planner.wrap_eth(10 ** 18) == {0x0B, <<2::256>> <> word(10 ** 18)}
      assert Planner.router_recipient() == "0x" <> String.duplicate("0", 39) <> "2"

      assert Planner.wrap_eth(5, @recipient) == {0x0B, address_word(@recipient) <> word(5)}
    end

    test "UNWRAP_WETH: the recipient and the least amount, the sender by default" do
      assert Planner.unwrap_weth(0) == {0x0C, <<1::256>> <> word(0)}
      assert Planner.unwrap_weth(7, @recipient) == {0x0C, address_word(@recipient) <> word(7)}
    end

    test "ETH for a token: wrapped, swapped by the router, the rest returned" do
      path = Planner.v3_path([@weth, @usdc], [500])
      swap = Planner.v3_swap_exact_in(path, 10, 9, payer_is_user: false)

      assert {<<0x0B, 0x00, 0x0C>>, [wrap, _swap, _rest], 99} =
               Planner.universal_router_execute_commands(
                 [Planner.wrap_eth(10), swap, Planner.unwrap_weth(0)],
                 99
               )

      assert wrap == <<2::256>> <> word(10)
    end
  end

  describe "v3_path/2" do
    test "packs token | fee | token | fee | token" do
      path = Planner.v3_path([@weth, @usdc, @owner], [500, 100])

      assert path == bin(@weth) <> <<0, 1, 244>> <> bin(@usdc) <> <<0, 0, 100>> <> bin(@owner)
    end

    test "needs one fee fewer than tokens" do
      assert_raise FunctionClauseError, fn -> Planner.v3_path([@weth, @usdc], []) end
    end
  end

  describe "universal_router_execute_commands/2" do
    test "packs the command bytes in order, with their inputs" do
      path = Planner.v3_path([@weth, @usdc], [500])
      swap_in = Planner.v3_swap_exact_in(path, 10, 9)
      swap_out = Planner.v3_swap_exact_out(path, 10, 11)

      assert Planner.universal_router_execute_commands([swap_in, swap_out], 99) ==
               {<<0x00, 0x01>>, [elem(swap_in, 1), elem(swap_out, 1)], 99}
    end

    test "universal_router_execute/2 is the V4_SWAP command through it" do
      plan = Planner.swap_exact_in_single(pool_key(), true, 1_000, 950)

      assert Planner.universal_router_execute(plan, 7) ==
               Planner.universal_router_execute_commands(
                 [{0x10, Planner.encode_unlock_data(plan)}],
                 7
               )
    end
  end
end
