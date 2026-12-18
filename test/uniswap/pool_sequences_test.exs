defmodule Uniswap.PoolSequencesTest do
  use ExUnit.Case, async: true

  import Uniswap.Test.GoldenVectors

  alias Uniswap.Math.FullMath
  alias Uniswap.Pool
  alias Uniswap.Pool.{Position, State, Tick}

  # Each fixture sequence was run against the real contracts (UniswapV3Pool at
  # v3-core v1.0.0, PoolManager at v4-core v4.0.0). Every operation records
  # its outputs or its revert, and the state after it: price, tick, active
  # liquidity and fee-growth globals in full, and the ticks, bitmap words and
  # positions it changed. The test rebuilds the full expected tick map, bitmap
  # and positions from those changes and compares the whole pool state after
  # every operation.

  @v3_errors %{
    {:string, "LOK"} => :pool_not_initialized,
    {:string, "AI"} => :pool_already_initialized,
    {:string, "TLU"} => :ticks_misordered,
    {:string, "TLM"} => :tick_lower_out_of_bounds,
    {:string, "TUM"} => :tick_upper_out_of_bounds,
    {:string, "LO"} => :tick_liquidity_overflow,
    {:string, "LS"} => :liquidity_underflow,
    {:string, "LA"} => :liquidity_overflow,
    {:string, "NP"} => :cannot_update_empty_position,
    {:string, "AS"} => :amount_specified_zero,
    {:string, "SPL"} => [:price_limit_already_exceeded, :price_limit_out_of_bounds],
    {:string, "L"} => :no_liquidity_to_receive_fees,
    {:string, "F0"} => :flash_fee_not_paid,
    {:string, "F1"} => :flash_fee_not_paid
  }

  # v3-core's reverts without a reason, by operation: `flipTick`'s `require`,
  # `setFeeProtocol`'s, and FullMath's in a flash's fee growth.
  @v3_unnamed %{
    "mint" => :tick_misaligned,
    "set_fee_protocol" => :invalid_fee_protocol,
    "flash" => :mul_div_overflow
  }

  @v4_errors %{
    swap_amount_cannot_be_zero: :amount_specified_zero,
    safe_cast_overflow: [:safe_cast_overflow, :liquidity_underflow, :liquidity_overflow]
  }

  # Checked-arithmetic panics (0x11), by operation: in a modify, a tick's
  # `liquidityNet`.
  @v4_overflow_panics %{"modify" => :liquidity_net_overflow}

  for version <- [:v3, :v4] do
    test "whole-pool sequences match #{version}-core" do
      sequences = load("#{unquote(version)}_pool.json")
      assert map_size(sequences) >= 9

      ops =
        for {name, [create | ops]} <- Enum.sort(sequences), reduce: 0 do
          count ->
            run_sequence(unquote(version), name, create, ops)
            count + length(ops)
        end

      assert ops > 350
    end
  end

  defp run_sequence(version, name, create, ops) do
    {:ok, state} = State.new(version, int(create["tick_spacing"]), int(create["fee"]))

    acc = %{
      version: version,
      name: name,
      state: state,
      lp_fee: nil,
      expected_ticks: %{},
      expected_bitmap: %{},
      expected_positions: %{}
    }

    ops
    |> Enum.with_index(1)
    |> Enum.reduce(acc, fn {op, index}, acc ->
      label = "#{version} #{name} op #{index}: #{inspect(Map.delete(op, "state"))}"
      acc = run_op(acc, op, label)
      acc = merge_changes(acc, op["state"])
      assert_state(acc, op["state"], label)
      acc
    end)
  end

  # ---------------------------------------------------------------------------
  # Operations
  # ---------------------------------------------------------------------------

  defp run_op(acc, %{"op" => "initialize"} = op, label) do
    check(acc, op, Pool.initialize(acc.state, int(op["sqrt_price"])), label, fn {:ok, state} ->
      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => kind} = op, label) when kind in ["mint", "burn", "modify"] do
    {owner, lower, upper, salt} = position_key(op)

    delta =
      case kind do
        "mint" -> int(op["amount"])
        "burn" -> -int(op["amount"])
        "modify" -> int(op["liquidity_delta"])
      end

    result = Pool.modify_liquidity(acc.state, owner, lower, upper, delta, salt: salt)

    check(acc, op, result, label, fn {:ok, state, r} ->
      assert_modify_amounts(acc.version, kind, op, r, label)
      assert_principal_sign(delta, r, label)
      assert r.fees_0 >= 0 and r.fees_1 >= 0, label
      assert r.position == State.position(state, owner, lower, upper, salt), label
      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => "collect"} = op, label) do
    {owner, lower, upper, _salt} = position_key(op)
    requested_0 = int(op["amount_0_requested"])
    requested_1 = int(op["amount_1_requested"])
    result = Pool.collect(acc.state, owner, lower, upper, requested_0, requested_1)

    check(acc, op, result, label, fn {:ok, state, r} ->
      # V3 returns the amounts paid out, as non-negative `uint128`s.
      assert r == %{collected_0: int(op["amount_0"]), collected_1: int(op["amount_1"])}, label
      assert r.collected_0 >= 0 and r.collected_1 >= 0, label
      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => "swap"} = op, label) do
    amount_specified = int(op["amount_specified"])

    exact_in? =
      if acc.version == :v3, do: amount_specified > 0, else: amount_specified < 0

    mode = if exact_in?, do: :exact_in, else: :exact_out
    opts = [sqrt_price_limit_x96: int(op["sqrt_price_limit"])]
    opts = if acc.lp_fee, do: Keyword.put(opts, :lp_fee_override, acc.lp_fee), else: opts

    result = Pool.swap(acc.state, op["zero_for_one"], {mode, abs(amount_specified)}, opts)

    check(acc, op, result, label, fn {:ok, state, r} ->
      assert_swap(acc.version, op, r, label)
      assert_steps(r, label)
      assert_crossed_ticks(acc, op, r, label)
      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => "flash"} = op, label) do
    {paid_0, paid_1} = {int(op["paid_0"]), int(op["paid_1"])}
    result = Pool.flash(acc.state, int(op["amount_0"]), int(op["amount_1"]), paid_0, paid_1)

    check(acc, op, result, label, fn {:ok, state, r} ->
      # The payment on top of the loan comes into the pool: positive.
      assert r == %{
               amount_0: paid_0,
               amount_1: paid_1,
               protocol_fee_0: int(op["protocol_fee_0"]),
               protocol_fee_1: int(op["protocol_fee_1"])
             },
             label

      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => "donate"} = op, label) do
    {amount_0, amount_1} = {int(op["amount_0"]), int(op["amount_1"])}

    check(acc, op, Pool.donate(acc.state, amount_0, amount_1), label, fn {:ok, state, r} ->
      # Paid into the pool: positive on the pool's side, negative in V4's delta.
      assert r == %{amount_0: amount_0, amount_1: amount_1}, label
      assert {-r.amount_0, -r.amount_1} == {int(op["delta_0"]), int(op["delta_1"])}, label
      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => "set_fee_protocol"} = op, label) do
    fees = {int(op["fee_protocol_0"]), int(op["fee_protocol_1"])}

    check(acc, op, Pool.set_protocol_fee(acc.state, fees), label, fn {:ok, state} ->
      %{acc | state: state}
    end)
  end

  defp run_op(acc, %{"op" => "set_protocol_fee"} = op, label) do
    {:ok, fees} = State.unpack_protocol_fee(:v4, int(op["protocol_fee"]))

    check(acc, op, Pool.set_protocol_fee(acc.state, fees), label, fn {:ok, state} ->
      %{acc | state: state}
    end)
  end

  # A dynamic-fee pool's LP fee is not part of the pool state; the test carries
  # it into each swap as the override.
  defp run_op(acc, %{"op" => "set_lp_fee"} = op, _label), do: %{acc | lp_fee: int(op["lp_fee"])}

  defp check(acc, %{"err" => err} = op, result, label, _on_ok) do
    overrides =
      case acc.version do
        :v3 ->
          Map.put(@v3_errors, :unnamed, Map.get(@v3_unnamed, op["op"], :unexpected))

        :v4 ->
          panic = Map.get(@v4_overflow_panics, op["op"], :arithmetic_overflow)
          Map.put(@v4_errors, {:panic, 0x11}, panic)
      end

    assert revert_matches?(result, expected_error(err, overrides)),
           "#{label} expected revert #{inspect(decode_revert(err))}, got #{inspect(result)}"

    acc
  end

  defp check(_acc, _op, {:error, _} = result, label, _on_ok),
    do: flunk("#{label} reverted with #{inspect(result)}")

  defp check(_acc, _op, result, _label, on_ok), do: on_ok.(result)

  # V3 `mint` returns the amounts paid in, `burn` the amounts removed, both as
  # non-negative `uint256`s.
  defp assert_modify_amounts(:v3, "mint", op, r, label) do
    assert {r.amount_0, r.amount_1} == {int(op["amount_0"]), int(op["amount_1"])}, label
  end

  defp assert_modify_amounts(:v3, "burn", op, r, label) do
    assert {-r.amount_0, -r.amount_1} == {int(op["amount_0"]), int(op["amount_1"])}, label
  end

  # V4 returns the caller's delta (principal and fees) and the fees separately.
  defp assert_modify_amounts(:v4, "modify", op, r, label) do
    assert {r.fees_0, r.fees_1} == {int(op["fees_0"]), int(op["fees_1"])}, label

    assert {r.fees_0 - r.amount_0, r.fees_1 - r.amount_1} ==
             {int(op["delta_0"]), int(op["delta_1"])},
           label
  end

  # Principal comes in when liquidity is added and goes out when it is removed.
  defp assert_principal_sign(delta, r, label) when delta >= 0,
    do: assert(r.amount_0 >= 0 and r.amount_1 >= 0, label)

  defp assert_principal_sign(_delta, r, label),
    do: assert(r.amount_0 <= 0 and r.amount_1 <= 0, label)

  defp assert_swap(:v3, op, r, label) do
    assert {r.amount_0, r.amount_1} == {int(op["amount_0"]), int(op["amount_1"])}, label
    assert r.protocol_fee_amount == int(op["protocol_fee"]), label
  end

  defp assert_swap(:v4, op, r, label) do
    assert {-r.amount_0, -r.amount_1} == {int(op["delta_0"]), int(op["delta_1"])}, label
    assert r.protocol_fee_amount == int(op["protocol_fee"]), label
    assert r.swap_fee == int(op["swap_fee"]), label
  end

  # The steps add up to the swap and chain from one to the next; only the last
  # is terminal. The input is paid in (positive), the output paid out.
  defp assert_steps(r, label) do
    [first | _] = r.steps
    last = List.last(r.steps)
    assert last.terminal?, label
    assert Enum.count(r.steps, & &1.terminal?) == 1, label

    input =
      Enum.sum(Enum.map(r.steps, &(&1.amount_in + &1.lp_fee_amount + &1.protocol_fee_amount)))

    output = Enum.sum(Enum.map(r.steps, & &1.amount_out))

    {paid, received} =
      if first.zero_for_one, do: {r.amount_0, r.amount_1}, else: {r.amount_1, r.amount_0}

    assert paid >= 0 and received <= 0, label
    assert {input, output} == {paid, -received}, label
    assert Enum.sum(Enum.map(r.steps, & &1.protocol_fee_amount)) == r.protocol_fee_amount, label

    r.steps
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(fn [a, b] -> assert a.sqrt_price_end_x96 == b.sqrt_price_start_x96, label end)
  end

  # The contract's own record of the crossings: crossing a tick sets its fee
  # growth outside to `global - outside`, so the ticks a swap crossed are the
  # ticks it changed, in the swap's direction. A crossing is invisible only when
  # `global - outside == outside` for both tokens (with no fees at all, say).
  defp assert_crossed_ticks(acc, op, r, label) do
    zero_for_one = op["zero_for_one"]
    order = if zero_for_one, do: :desc, else: :asc
    changed = op["state"]["ticks"] |> Enum.map(&int(&1["tick"])) |> Enum.sort(order)

    visible =
      for %{crossed_tick: tick} = step when tick != nil <- r.steps,
          crossing_changes_tick?(acc, tick, step, zero_for_one),
          do: tick

    assert visible == changed, "#{label} crossed #{inspect(visible)}, changed #{inspect(changed)}"
  end

  defp crossing_changes_tick?(acc, tick, step, zero_for_one) do
    assert %Tick{} = info = Map.get(acc.expected_ticks, tick), "crossed uninitialized #{tick}"

    {global_0, global_1} =
      if zero_for_one,
        do: {step.fee_growth_global_x128, acc.state.fee_growth_global_1_x128},
        else: {acc.state.fee_growth_global_0_x128, step.fee_growth_global_x128}

    FullMath.sub_u256(global_0, info.fee_growth_outside_0_x128) != info.fee_growth_outside_0_x128 or
      FullMath.sub_u256(global_1, info.fee_growth_outside_1_x128) !=
        info.fee_growth_outside_1_x128
  end

  # ---------------------------------------------------------------------------
  # State
  # ---------------------------------------------------------------------------

  defp merge_changes(acc, st) do
    ticks =
      Enum.reduce(st["ticks"], acc.expected_ticks, fn t, ticks ->
        tick = int(t["tick"])

        case int(t["liquidity_gross"]) do
          0 ->
            Map.delete(ticks, tick)

          gross ->
            Map.put(ticks, tick, %Tick{
              liquidity_gross: gross,
              liquidity_net: int(t["liquidity_net"]),
              fee_growth_outside_0_x128: int(t["fee_growth_outside_0"]),
              fee_growth_outside_1_x128: int(t["fee_growth_outside_1"])
            })
        end
      end)

    bitmap =
      Enum.reduce(st["bitmap"], acc.expected_bitmap, fn w, bitmap ->
        case int(w["value"]) do
          0 -> Map.delete(bitmap, int(w["word"]))
          value -> Map.put(bitmap, int(w["word"]), value)
        end
      end)

    positions =
      Enum.reduce(st["positions"], acc.expected_positions, fn p, positions ->
        position = %Position{
          liquidity: int(p["liquidity"]),
          fee_growth_inside_0_last_x128: int(p["fee_growth_inside_0_last"]),
          fee_growth_inside_1_last_x128: int(p["fee_growth_inside_1_last"]),
          tokens_owed_0: int(Map.get(p, "tokens_owed_0", "0")),
          tokens_owed_1: int(Map.get(p, "tokens_owed_1", "0"))
        }

        if Position.empty?(position),
          do: Map.delete(positions, position_key(p)),
          else: Map.put(positions, position_key(p), position)
      end)

    %{acc | expected_ticks: ticks, expected_bitmap: bitmap, expected_positions: positions}
  end

  defp assert_state(acc, st, label) do
    state = acc.state

    assert {state.sqrt_price_x96, state.tick, state.liquidity} ==
             {int(st["sqrt_price"]), int(st["tick"]), int(st["liquidity"])},
           label

    assert State.fee_growth_globals(state) ==
             {int(st["fee_growth_global_0"]), int(st["fee_growth_global_1"])},
           label

    assert State.packed_protocol_fee(state) == int(st["protocol_fee"] || st["fee_protocol"]),
           label

    assert_lp_fee(acc, st, label)
    assert state.ticks == acc.expected_ticks, label
    assert state.tick_bitmap == acc.expected_bitmap, label
    assert state.positions == acc.expected_positions, label
  end

  defp assert_lp_fee(%{version: :v3}, _st, _label), do: :ok

  defp assert_lp_fee(acc, st, label) do
    expected = if State.dynamic_fee?(acc.state), do: acc.lp_fee || 0, else: acc.state.fee
    assert int(st["lp_fee"]) == expected, label
  end

  # The harness's owners are numbered; V3 positions have the zero salt.
  defp position_key(%{"owner" => owner, "tick_lower" => lower, "tick_upper" => upper} = op),
    do: {owner, int(lower), int(upper), <<int(op["salt"] || "0")::256>>}
end
