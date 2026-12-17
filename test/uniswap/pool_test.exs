defmodule Uniswap.PoolTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Uniswap.Pool
  alias Uniswap.Pool.{State, Tick}
  alias Uniswap.Tick.Math, as: TickMath

  @q96 1 <<< 96
  @min_sqrt_price 4_295_128_739

  defp pool(version, fee \\ 3_000, spacing \\ 60) do
    {:ok, state} = State.new(version, spacing, fee)
    {:ok, state} = Pool.initialize(state, @q96)
    state
  end

  @owner "0x00000000000000000000000000000000000a11ce"

  defp mint(state, lower, upper, liquidity) do
    {:ok, state, _result} = Pool.modify_liquidity(state, @owner, lower, upper, liquidity)
    state
  end

  describe "API limits and reverts outside the sequences" do
    test "an uninitialized pool rejects everything but initialize" do
      for version <- [:v3, :v4] do
        {:ok, state} = State.new(version, 60, 3_000)
        assert Pool.swap(state, true, {:exact_in, 1}) == {:error, :pool_not_initialized}

        assert Pool.modify_liquidity(state, @owner, -60, 60, 1) ==
                 {:error, :pool_not_initialized}

        assert Pool.set_protocol_fee(state, {0, 0}) == {:error, :pool_not_initialized}
        assert Pool.initialize(state, @min_sqrt_price - 1) == {:error, :invalid_sqrt_price}
        {:ok, state} = Pool.initialize(state, @q96)
        assert Pool.initialize(state, @q96) == {:error, :pool_already_initialized}
      end
    end

    test "donate is V4 only and flash V3 only" do
      assert Pool.donate(pool(:v3), 1, 1) == {:error, :unsupported_for_version}
      assert Pool.flash(pool(:v4), 1, 1, 1, 1) == {:error, :unsupported_for_version}
      assert Pool.donate(pool(:v4), 1, 1) == {:error, :no_liquidity_to_receive_fees}
    end

    test "a dynamic-fee pool needs the LP fee passed in" do
      state = mint(pool(:v4, 0x800000), -600, 600, 10 ** 18)

      assert Pool.swap(state, true, {:exact_in, 1_000}) == {:error, :dynamic_fee_not_supported}

      assert Pool.swap(state, true, {:exact_in, 1_000}, lp_fee_override: 1_000_001) ==
               {:error, :lp_fee_too_large}

      assert {:ok, _state, %{swap_fee: 500}} =
               Pool.swap(state, true, {:exact_in, 1_000}, lp_fee_override: 500)

      assert Pool.swap(pool(:v4), true, {:exact_in, 1}, lp_fee_override: 500) ==
               {:error, :lp_fee_override_not_allowed}
    end

    test "a V4 pool with a 100% fee cannot swap exact output" do
      state = mint(pool(:v4, 1_000_000), -600, 600, 10 ** 18)
      assert Pool.swap(state, true, {:exact_out, 1}) == {:error, :invalid_fee_for_exact_out}
      assert {:ok, _state, %{amount_1: 0}} = Pool.swap(state, true, {:exact_in, 1_000})
    end
  end

  describe "swap steps" do
    test "step through every initialized tick with the pool's math" do
      for version <- [:v3, :v4] do
        state = pool(version)
        state = mint(state, -600, 600, 10 ** 18)
        state = mint(state, -180, -60, 3 * 10 ** 17)
        state = mint(state, -120, 120, 5 * 10 ** 17)
        {:ok, state} = Pool.set_protocol_fee(state, protocol_fee(version))

        {:ok, after_swap, result} =
          Pool.swap(state, true, {:exact_in, 10 ** 17}, sqrt_price_limit_x96: sqrt_at(-300))

        steps = result.steps
        assert result.protocol_fee_amount > 0

        assert Enum.map(Enum.filter(steps, & &1.crossed_tick), & &1.crossed_tick) == [
                 -60,
                 -120,
                 -180
               ]

        assert List.last(steps).terminal?
        assert List.last(steps).sqrt_price_end_x96 == after_swap.sqrt_price_x96
        assert List.last(steps).fee_growth_global_x128 == after_swap.fee_growth_global_0_x128

        Enum.reduce(steps, state, fn step, state ->
          assert step.sqrt_price_start_x96 == state.sqrt_price_x96
          assert step.liquidity == state.liquidity

          {:ok, {tick_next, _initialized?, _sqrt}} =
            Pool.next_tick_boundary(state, state.tick, true)

          assert step.tick_next == tick_next

          {:ok, {lp_fee, protocol_fee}} =
            Pool.split_step_fee(
              state,
              true,
              result.swap_fee,
              step.amount_in,
              step.lp_fee_amount + step.protocol_fee_amount
            )

          assert {lp_fee, protocol_fee} == {step.lp_fee_amount, step.protocol_fee_amount}

          {:ok, increment} = Pool.fee_growth_increment(version, lp_fee, step.liquidity)
          assert step.fee_growth_global_x128 == state.fee_growth_global_0_x128 + increment

          %{
            state
            | sqrt_price_x96: step.sqrt_price_end_x96,
              tick: step.tick_end,
              fee_growth_global_0_x128: step.fee_growth_global_x128,
              liquidity: liquidity_after(state, step)
          }
        end)
      end
    end

    test "an exact-output swap stops at the price limit with less than asked" do
      state = pool(:v4)
      state = mint(state, -120, 120, 10 ** 15)
      limit = sqrt_at(-60)

      {:ok, state, result} =
        Pool.swap(state, true, {:exact_out, 10 ** 18}, sqrt_price_limit_x96: limit)

      assert state.sqrt_price_x96 == limit
      assert -result.amount_1 < 10 ** 18
    end
  end

  describe "positions" do
    test "V3 owes fees and burned principal until collected" do
      state = pool(:v3) |> mint(-600, 600, 10 ** 18)
      {:ok, state, _} = Pool.swap(state, true, {:exact_in, 10 ** 16})
      {:ok, state, burn} = Pool.modify_liquidity(state, @owner, -600, 600, -(10 ** 18))

      owed_0 = burn.fees_0 - burn.amount_0
      assert burn.fees_0 > 0 and burn.fees_1 == 0
      assert State.position(state, @owner, -600, 600) == burn.position

      assert {burn.position.tokens_owed_0, burn.position.tokens_owed_1} ==
               {owed_0, -burn.amount_1}

      assert state.ticks == %{} and state.tick_bitmap == %{}

      {:ok, state, collected} = Pool.collect(state, @owner, -600, 600, 7, 10 ** 30)
      assert collected == %{collected_0: 7, collected_1: -burn.amount_1}
      assert State.position(state, @owner, -600, 600).tokens_owed_0 == owed_0 - 7

      {:ok, state, collected} = Pool.collect(state, @owner, -600, 600, 10 ** 30, 0)
      assert collected == %{collected_0: owed_0 - 7, collected_1: 0}
      # The fee checkpoint stays, as in the contract's storage.
      assert %{
               liquidity: 0,
               tokens_owed_0: 0,
               tokens_owed_1: 0,
               fee_growth_inside_0_last_x128: checkpoint
             } =
               State.position(state, @owner, -600, 600)

      assert checkpoint > 0
    end

    test "V4 pays fees out on every change, and a poke settles them" do
      state = pool(:v4) |> mint(-600, 600, 10 ** 18)
      {:ok, state, donated} = Pool.donate(state, 10 ** 12, 3 * 10 ** 12)
      assert donated == %{amount_0: 10 ** 12, amount_1: 3 * 10 ** 12}
      {:ok, state, poke} = Pool.modify_liquidity(state, @owner, -600, 600, 0)

      assert {poke.fees_0, poke.fees_1, poke.amount_0, poke.amount_1} ==
               {10 ** 12 - 1, 3 * 10 ** 12 - 1, 0, 0}

      assert {poke.position.tokens_owed_0, poke.position.tokens_owed_1} == {0, 0}
      {:ok, _state, again} = Pool.modify_liquidity(state, @owner, -600, 600, 0)
      assert {again.fees_0, again.fees_1} == {0, 0}

      assert Pool.modify_liquidity(state, "another owner", -600, 600, 0) ==
               {:error, :cannot_update_empty_position}

      assert Pool.collect(state, @owner, -600, 600, 1, 1) == {:error, :unsupported_for_version}
    end

    test "V4 keys positions by salt; V3 has none" do
      salt = <<7::256>>
      state = pool(:v4) |> mint(-600, 600, 10 ** 18)
      {:ok, state, _} = Pool.modify_liquidity(state, @owner, -600, 600, 5, salt: salt)

      assert State.position(state, @owner, -600, 600, salt).liquidity == 5
      assert State.position(state, @owner, -600, 600).liquidity == 10 ** 18
      assert State.tick_info(state, -600).liquidity_gross == 10 ** 18 + 5
      assert State.tick_bitmap_word(state, -1) > 0

      assert Pool.modify_liquidity(state, @owner, -600, 600, 1, salt: <<7>>) ==
               {:error, :invalid_salt}

      assert Pool.modify_liquidity(pool(:v3), @owner, -600, 600, 1, salt: salt) ==
               {:error, :unsupported_for_version}
    end
  end

  describe "arguments outside a function's domain" do
    # Each call returns `{:error, reason}`: none raises.
    test "return an error atom" do
      v3 = mint(pool(:v3), -600, 600, 10 ** 18)
      v4 = mint(pool(:v4), -600, 600, 10 ** 18)
      dynamic = mint(pool(:v4, 0x800000), -600, 600, 10 ** 18)
      {:ok, fresh} = State.new(:v4, 60, 3_000)

      cases = [
        # initialize/2
        {"initialize: not a state", fn -> Pool.initialize(:state, @q96) end, :invalid_state},
        {"initialize: negative", fn -> Pool.initialize(fresh, -1) end, :invalid_sqrt_price},
        {"initialize: float", fn -> Pool.initialize(fresh, 1.0) end, :invalid_sqrt_price},
        {"initialize: nil", fn -> Pool.initialize(fresh, nil) end, :invalid_sqrt_price},
        # set_protocol_fee/2
        {"v4 protocol fee: negative", fn -> Pool.set_protocol_fee(v4, {-1, 0}) end,
         :invalid_protocol_fee},
        {"v4 protocol fee: float", fn -> Pool.set_protocol_fee(v4, {0, 1.0}) end,
         :invalid_protocol_fee},
        {"v4 protocol fee: not a pair", fn -> Pool.set_protocol_fee(v4, 4) end,
         :invalid_protocol_fee},
        {"v4 protocol fee: too large", fn -> Pool.set_protocol_fee(v4, {0, 1_001}) end,
         :protocol_fee_too_large},
        {"v3 fee protocol: negative", fn -> Pool.set_protocol_fee(v3, {-1, 0}) end,
         :invalid_fee_protocol},
        {"v3 fee protocol: not a pair", fn -> Pool.set_protocol_fee(v3, 4) end,
         :invalid_fee_protocol},
        {"protocol fee: not a state", fn -> Pool.set_protocol_fee(nil, {0, 0}) end,
         :invalid_state},
        # modify_liquidity/6
        {"modify: not a state", fn -> Pool.modify_liquidity(%{}, @owner, -60, 60, 1) end,
         :invalid_state},
        {"modify: float tick", fn -> Pool.modify_liquidity(v4, @owner, -60.0, 60, 1) end,
         :invalid_tick},
        {"modify: nil tick", fn -> Pool.modify_liquidity(v4, @owner, -60, nil, 1) end,
         :invalid_tick},
        {"modify: float delta", fn -> Pool.modify_liquidity(v4, @owner, -60, 60, 1.0) end,
         :invalid_amount},
        {"modify: options", fn -> Pool.modify_liquidity(v4, @owner, -60, 60, 1, :salt) end,
         :invalid_argument},
        {"modify: not a keyword", fn -> Pool.modify_liquidity(v4, @owner, -60, 60, 1, [1]) end,
         :invalid_argument},
        {"modify: salt", fn -> Pool.modify_liquidity(v4, @owner, -60, 60, 1, salt: 0) end,
         :invalid_salt},
        {"v3 modify: delta of int128 min",
         fn -> Pool.modify_liquidity(v3, @owner, -60, 60, -(1 <<< 127)) end, :safe_cast_overflow},
        {"v4 modify: delta past int128",
         fn -> Pool.modify_liquidity(v4, @owner, -60, 60, 1 <<< 127) end, :safe_cast_overflow},
        # collect/6
        {"collect: not a state", fn -> Pool.collect(:state, @owner, -600, 600, 0, 0) end,
         :invalid_state},
        {"collect: nil tick", fn -> Pool.collect(v3, @owner, nil, 600, 0, 0) end, :invalid_tick},
        {"collect: negative", fn -> Pool.collect(v3, @owner, -600, 600, -1, 0) end,
         :invalid_amount},
        {"collect: past uint128", fn -> Pool.collect(v3, @owner, -600, 600, 0, 1 <<< 128) end,
         :invalid_amount},
        {"collect: float", fn -> Pool.collect(v3, @owner, -600, 600, 1.0, 0) end,
         :invalid_amount},
        # fee_growth_inside/3
        {"fee growth inside: not a state", fn -> Pool.fee_growth_inside(nil, -60, 60) end,
         :invalid_state},
        {"fee growth inside: tick", fn -> Pool.fee_growth_inside(v4, -60, "60") end,
         :invalid_tick},
        # swap/4
        {"swap: not a state", fn -> Pool.swap(:state, true, {:exact_in, 5}) end, :invalid_state},
        {"swap: direction", fn -> Pool.swap(v4, nil, {:exact_in, 5}) end, :invalid_direction},
        {"swap: negative amount", fn -> Pool.swap(v4, true, {:exact_in, -5}) end,
         :invalid_amount},
        {"swap: float amount", fn -> Pool.swap(v4, true, {:exact_out, 5.0}) end, :invalid_amount},
        {"swap: unknown mode", fn -> Pool.swap(v4, true, {:exact, 5}) end, :invalid_swap_mode},
        {"swap: bare amount", fn -> Pool.swap(v4, true, 5) end, :invalid_swap_mode},
        {"swap: options", fn -> Pool.swap(v4, true, {:exact_in, 5}, :limit) end,
         :invalid_argument},
        {"swap: nil limit",
         fn -> Pool.swap(v4, true, {:exact_in, 5}, sqrt_price_limit_x96: nil) end,
         :invalid_sqrt_price},
        {"swap: negative override on a static pool",
         fn -> Pool.swap(v4, true, {:exact_in, 5}, lp_fee_override: -1) end, :invalid_lp_fee},
        {"swap: negative override",
         fn -> Pool.swap(dynamic, true, {:exact_in, 5}, lp_fee_override: -1) end,
         :invalid_lp_fee},
        {"swap: float override",
         fn -> Pool.swap(dynamic, true, {:exact_in, 5}, lp_fee_override: 1.0) end,
         :invalid_lp_fee},
        {"v3 swap: override", fn -> Pool.swap(v3, true, {:exact_in, 5}, lp_fee_override: 0) end,
         :lp_fee_override_not_allowed},
        {"v4 swap: exact output past int256",
         fn -> Pool.swap(v4, true, {:exact_out, 1 <<< 255}) end, :safe_cast_overflow},
        {"v3 swap: exact input past int256",
         fn -> Pool.swap(v3, true, {:exact_in, 1 <<< 255}) end, :safe_cast_overflow},
        # next_tick_boundary/3, split_step_fee/5, fee_growth_increment/3
        {"boundary: not a state", fn -> Pool.next_tick_boundary(nil, 0, true) end,
         :invalid_state},
        {"boundary: tick", fn -> Pool.next_tick_boundary(v4, 0.0, true) end, :invalid_tick},
        {"boundary: direction", fn -> Pool.next_tick_boundary(v4, 0, 1) end, :invalid_direction},
        {"split: not a state", fn -> Pool.split_step_fee(nil, true, 3_000, 1, 1) end,
         :invalid_state},
        {"split: direction", fn -> Pool.split_step_fee(v4, :up, 3_000, 1, 1) end,
         :invalid_direction},
        {"split: swap fee", fn -> Pool.split_step_fee(v4, true, -1, 1, 1) end, :invalid_lp_fee},
        {"split: amount", fn -> Pool.split_step_fee(v4, true, 3_000, -1, 1) end, :invalid_amount},
        {"increment: version", fn -> Pool.fee_growth_increment(:v5, 1, 1) end, :invalid_argument},
        {"increment: zero liquidity", fn -> Pool.fee_growth_increment(:v4, 1, 0) end,
         :division_by_zero},
        {"increment: negative fee", fn -> Pool.fee_growth_increment(:v3, -1, 1) end,
         :invalid_amount},
        {"increment: liquidity past uint128",
         fn -> Pool.fee_growth_increment(:v3, 1, 1 <<< 128) end, :invalid_amount},
        # donate/3
        {"donate: not a state", fn -> Pool.donate(:state, 1, 1) end, :invalid_state},
        {"donate: negative", fn -> Pool.donate(v4, -1, 0) end, :invalid_amount},
        {"donate: past uint256", fn -> Pool.donate(v4, 0, 1 <<< 256) end, :invalid_amount},
        {"donate: float", fn -> Pool.donate(v4, 1.0, 0) end, :invalid_amount},
        {"donate: past int128", fn -> Pool.donate(v4, 1 <<< 127, 0) end, :safe_cast_overflow},
        # flash/5
        {"flash: not a state", fn -> Pool.flash(nil, 1, 1, 1, 1) end, :invalid_state},
        {"flash: negative amount", fn -> Pool.flash(v3, -1, 0, 0, 0) end, :invalid_amount},
        {"flash: negative payment", fn -> Pool.flash(v3, 0, 0, 0, -1) end, :invalid_amount},
        {"flash: past uint256", fn -> Pool.flash(v3, 1 <<< 256, 0, 0, 0) end, :invalid_amount},
        # State.new/3 and State.unpack_protocol_fee/2
        {"new: version", fn -> State.new(:v5, 60, 3_000) end, :invalid_version},
        {"new: float spacing", fn -> State.new(:v4, 1.5, 3_000) end, :invalid_tick_spacing},
        {"new: fee", fn -> State.new(:v3, 60, "3000") end, :invalid_fee},
        {"unpack: past uint24", fn -> State.unpack_protocol_fee(:v4, 1 <<< 24) end,
         :invalid_protocol_fee},
        {"unpack: past uint8", fn -> State.unpack_protocol_fee(:v3, 256) end,
         :invalid_protocol_fee},
        {"unpack: negative", fn -> State.unpack_protocol_fee(:v4, -1) end, :invalid_protocol_fee}
      ]

      for {label, call, reason} <- cases do
        assert call.() == {:error, reason}, label
      end
    end

    test "a rejected V4 protocol fee leaves the pool usable" do
      v4 = mint(pool(:v4), -600, 600, 10 ** 18)
      assert Pool.set_protocol_fee(v4, {-1, 0}) == {:error, :invalid_protocol_fee}
      assert State.packed_protocol_fee(v4) == 0
      assert {:ok, _state, _result} = Pool.swap(v4, true, {:exact_in, 1_000})
    end
  end

  defp protocol_fee(:v3), do: {4, 4}
  defp protocol_fee(:v4), do: {500, 500}

  defp sqrt_at(tick) do
    {:ok, sqrt_price} = TickMath.sqrt_ratio_at_tick(tick)
    sqrt_price
  end

  defp liquidity_after(state, %{crossed_tick: nil}), do: state.liquidity

  defp liquidity_after(state, %{crossed_tick: tick}),
    do: state.liquidity - Tick.get(state.ticks, tick).liquidity_net
end
