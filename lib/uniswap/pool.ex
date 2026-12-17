defmodule Uniswap.Pool do
  @moduledoc """
  The Uniswap pool core, on a pool's state (`Uniswap.Pool.State`): an exact
  port of v4-core's `Pool` library with the checks its `PoolManager` adds
  (`v4.0.0`), and of v3-core's `UniswapV3Pool` (`v1.0.0`) where the two
  differ.

  Every function is pure: it takes a state and returns a new one. A Solidity
  revert is `{:error, reason}`, and a reverted operation changes nothing.
  Unchecked arithmetic wraps as on chain: V3 compiles with Solidity 0.7 (no
  overflow checks), V4 with 0.8 (checked unless marked `unchecked`).

  ## Signs and conventions

  Every result field named `amount_0` or `amount_1` is **from the pool's
  side**: positive is paid into the pool, negative is paid out. This is V3's
  convention (`swap`'s return values and `_modifyPosition`'s); V4's
  `BalanceDelta` is from the caller's side, the negation. Fields that can only
  be payouts or cuts are non-negative magnitudes named for what they are:

  | Function | Field | Sign |
  |---|---|---|
  | `modify_liquidity/6` | `amount_0`, `amount_1` | principal: positive when liquidity is added (rounded up), negative when it is removed (rounded down) |
  | `modify_liquidity/6` | `fees_0`, `fees_1` | `>= 0`: fees credited to the position; V3 adds them to `tokens_owed_*`, V4 pays them out in the same call |
  | `collect/6` | `collected_0`, `collected_1` | `>= 0`: paid out of the pool |
  | `swap/4` | `amount_0`, `amount_1` | the input positive, the output negative (or zero) |
  | `swap/4` | `protocol_fee_amount` | `>= 0`: the protocol's cut, in the input token, part of the input |
  | `donate/3` | `amount_0`, `amount_1` | `>= 0`: paid in |
  | `flash/5` | `amount_0`, `amount_1` | `>= 0`: paid in on top of the loan (the fee and any surplus) |
  | `flash/5` | `protocol_fee_0`, `protocol_fee_1` | `>= 0`: the protocol's cut of that payment |

  V4's caller `BalanceDelta` from these results: `modifyLiquidity` returns
  `{fees_0 - amount_0, fees_1 - amount_1}` as the caller delta and
  `{fees_0, fees_1}` as the fees accrued; `swap` and `donate` return
  `{-amount_0, -amount_1}`. V3's return values: `mint` returns `amount_0` and
  `amount_1`, `burn` their negation, `swap` them as they are, `collect` the
  collected amounts.

  Swaps take `{:exact_in, amount}` or `{:exact_out, amount}` and convert to
  each version's sign for `amountSpecified` (V3: positive is exact input; V4:
  negative is exact input). `protocol_fee` tuples are
  `{zero_for_one, one_for_zero}`; see `Uniswap.Pool.State`.

  ## Reverts

  V3 reverts with short strings or none, V4 with named errors. Both map to the
  same atoms where the condition is the same:

  | Atom | V3 | V4 |
  |---|---|---|
  | `:pool_not_initialized` | `LOK` (the lock is closed until `initialize`) | `PoolNotInitialized` |
  | `:pool_already_initialized` | `AI` | `PoolAlreadyInitialized` |
  | `:invalid_sqrt_price` | `R` | `InvalidSqrtPrice` |
  | `:ticks_misordered` | `TLU` | `TicksMisordered` |
  | `:tick_lower_out_of_bounds` | `TLM` | `TickLowerOutOfBounds` |
  | `:tick_upper_out_of_bounds` | `TUM` | `TickUpperOutOfBounds` |
  | `:tick_misaligned` | `flipTick`'s bare `require` | `TickMisaligned` |
  | `:tick_liquidity_overflow` | `LO` | `TickLiquidityOverflow` |
  | `:liquidity_underflow`, `:liquidity_overflow` | `LS`, `LA` | `SafeCastOverflow` |
  | `:liquidity_net_overflow` | `SafeCast.toInt128` | checked `int128` arithmetic |
  | `:cannot_update_empty_position` | `NP` | `CannotUpdateEmptyPosition` |
  | `:amount_specified_zero` | `AS` | `SwapAmountCannotBeZero` |
  | `:price_limit_already_exceeded`, `:price_limit_out_of_bounds` | `SPL` | `PriceLimitAlreadyExceeded`, `PriceLimitOutOfBounds` |
  | `:invalid_fee_for_exact_out` | | `InvalidFeeForExactOut` |
  | `:lp_fee_too_large` | | `LPFeeTooLarge` |
  | `:no_liquidity_to_receive_fees` | `L` (flash) | `NoLiquidityToReceiveFees` |
  | `:flash_fee_not_paid` | `F0`, `F1` | |
  | `:invalid_fee_protocol` | `setFeeProtocol`'s bare `require` | |
  | `:protocol_fee_too_large` | | `ProtocolFeeTooLarge` |
  | `:safe_cast_overflow` | `SafeCast` | `SafeCastOverflow` |
  | `:arithmetic_overflow` | `LowGasSafeMath` | checked arithmetic (panic `0x11`) |

  plus the math errors of `Uniswap.Math.FullMath` and
  `Uniswap.Math.SqrtPriceMath`.

  Other errors are not reverts but the limits of this API:

    * `:unsupported_for_version` — `donate/3` on V3; `flash/5` and
      `collect/6` on V4; a salt on V3;
    * `:dynamic_fee_not_supported` — a V4 dynamic-fee swap without
      `:lp_fee_override`;
    * `:lp_fee_override_not_allowed` — an override on a pool whose fee is
      static;
    * `t:argument_error/0` — an argument outside the function's domain
      (a wrong type, a negative amount, an amount wider than its Solidity
      type), which no contract call could pass. No function raises on its
      arguments.

  ## Swap building blocks

  `swap/4` returns every step of its loop as data (`Uniswap.Pool.Step`), and
  `next_tick_boundary/3`, `split_step_fee/5`, `fee_growth_increment/3` and
  `fee_growth_inside/3` expose the pieces of a step, so a caller can step
  through a swap exactly as the contract does.
  """

  import Bitwise

  alias Uniswap.Math.{FullMath, LiquidityMath, SqrtPriceMath, SwapMath}
  alias Uniswap.Pool.{Position, State, Step, Tick}
  alias Uniswap.Tick.Bitmap
  alias Uniswap.Tick.Math, as: TickMath
  alias Uniswap.V4.ProtocolFee

  @min_tick -887_272
  @max_tick 887_272
  @min_sqrt_price 4_295_128_739
  @max_sqrt_price 1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_342
  @q128 1 <<< 128
  @uint128_max (1 <<< 128) - 1
  @uint256_max (1 <<< 256) - 1
  @int128_min -(1 <<< 127)
  @int128_max (1 <<< 127) - 1
  @int256_min -(1 <<< 255)
  @int256_max (1 <<< 255) - 1
  @pips_denominator 1_000_000
  @max_lp_fee 1_000_000
  @v3_fee_protocol_min 4
  @v3_fee_protocol_max 10

  @typedoc "A swap amount: how much goes in, or how much must come out."
  @type amount_specified :: {:exact_in, non_neg_integer()} | {:exact_out, non_neg_integer()}

  @typedoc """
  The result of `modify_liquidity/6`.

    * `:amount_0`, `:amount_1` — principal, from the pool's side: positive
      when liquidity is added (rounded up), negative when it is removed
      (rounded down);
    * `:fees_0`, `:fees_1` — fees credited to the position since its last
      update, `>= 0`: added to `tokens_owed_*` in V3, paid out in the same
      call in V4;
    * `:position` — the position after the change;
    * `:flipped_lower`, `:flipped_upper` — whether the tick was initialized or
      cleared.
  """
  @type modify_liquidity_result :: %{
          amount_0: integer(),
          amount_1: integer(),
          fees_0: non_neg_integer(),
          fees_1: non_neg_integer(),
          position: Position.t(),
          flipped_lower: boolean(),
          flipped_upper: boolean()
        }

  @typedoc """
  The result of `swap/4`.

    * `:amount_0`, `:amount_1` — from the pool's side: the input is positive,
      the output negative;
    * `:swap_fee` — the fee in pips the steps used (V3: the pool fee; V4: the
      LP fee with the protocol fee folded in, as the `Swap` event's `fee`);
    * `:protocol_fee_amount` — the protocol's cut in the input token (V3 sums
      it in a `uint128`, as the pool does);
    * `:steps` — every step of the swap loop, in order.
  """
  @type swap_result :: %{
          amount_0: integer(),
          amount_1: integer(),
          swap_fee: non_neg_integer(),
          protocol_fee_amount: non_neg_integer(),
          steps: [Step.t()]
        }

  @typedoc "The math errors a swap step can raise."
  @type math_error :: SwapMath.error() | :invalid_price

  @typedoc """
  An argument outside a function's domain:

    * `:invalid_state` — not a `Uniswap.Pool.State`;
    * `:invalid_tick` — a tick that is not an integer;
    * `:invalid_amount` — an amount that is not an integer within its
      Solidity type (`uint256`, `uint128` for collect requests, `int128` for
      a liquidity delta's type, non-negative for swaps);
    * `:invalid_direction` — a swap direction that is not a boolean;
    * `:invalid_swap_mode` — an amount that is not `{:exact_in, n}` or
      `{:exact_out, n}`;
    * `:invalid_sqrt_price` — a price that is not an integer;
    * `:invalid_lp_fee` — an LP fee override that is not a non-negative
      integer;
    * `:invalid_protocol_fee` — a V4 protocol fee that is not a pair of
      non-negative integers (V3 reverts `:invalid_fee_protocol`);
    * `:invalid_salt` — a salt that is not 32 bytes;
    * `:invalid_argument` — options that are not a keyword list, or another
      argument of the wrong type.
  """
  @type argument_error ::
          :invalid_state
          | :invalid_tick
          | :invalid_amount
          | :invalid_direction
          | :invalid_swap_mode
          | :invalid_sqrt_price
          | :invalid_lp_fee
          | :invalid_protocol_fee
          | :invalid_salt
          | :invalid_argument

  @typedoc "The result of `collect/6`: the amounts paid out, each `>= 0`."
  @type collect_result :: %{collected_0: non_neg_integer(), collected_1: non_neg_integer()}

  @typedoc "The result of `donate/3`: the amounts paid in, from the pool's side."
  @type donate_result :: %{amount_0: non_neg_integer(), amount_1: non_neg_integer()}

  @typedoc """
  The result of `flash/5`: what was paid in on top of the loan, from the
  pool's side, and the protocol's cut of it (truncated to `uint128`, as the
  pool adds it).
  """
  @type flash_result :: %{
          amount_0: non_neg_integer(),
          amount_1: non_neg_integer(),
          protocol_fee_0: non_neg_integer(),
          protocol_fee_1: non_neg_integer()
        }

  # ---------------------------------------------------------------------------
  # Initialize and protocol fee
  # ---------------------------------------------------------------------------

  @doc """
  Sets the initial price of an uninitialized pool (`initialize`), and its tick
  from the price. The protocol fee starts at zero.
  """
  @spec initialize(State.t(), non_neg_integer()) ::
          {:ok, State.t()}
          | {:error, :pool_already_initialized | :invalid_sqrt_price | :invalid_state}
  def initialize(%State{} = state, sqrt_price_x96) when is_integer(sqrt_price_x96) do
    if State.initialized?(state) do
      {:error, :pool_already_initialized}
    else
      case TickMath.tick_at_sqrt_ratio(sqrt_price_x96) do
        {:ok, tick} ->
          {:ok, %{state | sqrt_price_x96: sqrt_price_x96, tick: tick, protocol_fee: {0, 0}}}

        {:error, :invalid_sqrt_ratio} ->
          {:error, :invalid_sqrt_price}
      end
    end
  end

  def initialize(%State{}, _sqrt_price_x96), do: {:error, :invalid_sqrt_price}
  def initialize(_state, _sqrt_price_x96), do: {:error, :invalid_state}

  @doc """
  Replaces the protocol fee used by later swaps: V3 `setFeeProtocol` (each
  value 0 or 4..10, the denominator of the protocol's share of the swap fee),
  V4 `setProtocolFee` (each value at most 1,000 pips of the input).

  A V3 value outside 0 and 4..10 reverts `:invalid_fee_protocol`. A V4 value
  above 1,000 reverts `:protocol_fee_too_large`; one that is not a
  non-negative integer, which a `uint24` cannot hold, is
  `:invalid_protocol_fee`.
  """
  @spec set_protocol_fee(State.t(), {non_neg_integer(), non_neg_integer()}) ::
          {:ok, State.t()}
          | {:error,
             :pool_not_initialized
             | :invalid_fee_protocol
             | :protocol_fee_too_large
             | :invalid_protocol_fee
             | :invalid_state}
  def set_protocol_fee(%State{version: :v3} = state, {fee_0, fee_1} = fees)
      when is_integer(fee_0) and is_integer(fee_1) do
    cond do
      not State.initialized?(state) ->
        {:error, :pool_not_initialized}

      not (valid_v3_fee_protocol?(fee_0) and valid_v3_fee_protocol?(fee_1)) ->
        {:error, :invalid_fee_protocol}

      true ->
        {:ok, %{state | protocol_fee: fees}}
    end
  end

  def set_protocol_fee(%State{version: :v4} = state, {fee_0, fee_1} = fees)
      when is_integer(fee_0) and fee_0 >= 0 and is_integer(fee_1) and fee_1 >= 0 do
    cond do
      fee_0 > ProtocolFee.max_protocol_fee() or fee_1 > ProtocolFee.max_protocol_fee() ->
        {:error, :protocol_fee_too_large}

      not State.initialized?(state) ->
        {:error, :pool_not_initialized}

      true ->
        {:ok, %{state | protocol_fee: fees}}
    end
  end

  def set_protocol_fee(%State{version: :v3}, _fees), do: {:error, :invalid_fee_protocol}
  def set_protocol_fee(%State{version: :v4}, _fees), do: {:error, :invalid_protocol_fee}
  def set_protocol_fee(_state, _fees), do: {:error, :invalid_state}

  defp valid_v3_fee_protocol?(fee),
    do: fee == 0 or (fee >= @v3_fee_protocol_min and fee <= @v3_fee_protocol_max)

  # ---------------------------------------------------------------------------
  # Liquidity
  # ---------------------------------------------------------------------------

  @doc """
  Adds (`liquidity_delta > 0`) or removes liquidity in `[tick_lower,
  tick_upper)` for `owner`'s position: V3 `mint` (positive delta) and `burn`
  (negative or zero delta), V4 `modifyLiquidity`.

  The ticks are updated (gross and net liquidity, fee growth outside on
  initialization, the bitmap), the active liquidity changes if the pool's
  stored tick is in range, and the principal is returned
  (`t:modify_liquidity_result/0`).

  The position is updated with fee accounting: its fees since the last update
  are computed from the fee growth inside the range, and its checkpoint is
  moved. V3 adds them, and the principal of a burn, to `tokens_owed_*`; V4
  returns them as paid. A zero delta is a poke that only settles fees; it
  reverts on an empty position.

  Options:

    * `:salt` — V4 only: the position's salt, a 32-byte binary (default
      `bytes32(0)`). A V3 pool returns `{:error, :unsupported_for_version}`
      for any other salt; anything but 32 bytes is `{:error, :invalid_salt}`.
  """
  @spec modify_liquidity(
          State.t(),
          Position.owner(),
          integer(),
          integer(),
          integer(),
          keyword()
        ) ::
          {:ok, State.t(), modify_liquidity_result()} | {:error, atom()}
  def modify_liquidity(state, owner, tick_lower, tick_upper, liquidity_delta, opts \\ [])

  def modify_liquidity(%State{} = state, owner, tick_lower, tick_upper, liquidity_delta, opts)
      when is_integer(tick_lower) and is_integer(tick_upper) and is_integer(liquidity_delta) and
             is_list(opts) do
    with :ok <- check_opts(opts),
         {:ok, salt} <- position_salt(state.version, opts),
         :ok <- check_initialized(state),
         :ok <- check_liquidity_delta(state.version, liquidity_delta),
         :ok <- check_ticks(tick_lower, tick_upper),
         {:ok, ticks, flipped_lower, flipped_upper} <-
           update_ticks(state, tick_lower, tick_upper, liquidity_delta),
         {:ok, bitmap} <-
           flip_ticks(state, [{flipped_lower, tick_lower}, {flipped_upper, tick_upper}]),
         key = {owner, tick_lower, tick_upper, salt},
         fee_growth_inside =
           Tick.fee_growth_inside(
             ticks,
             tick_lower,
             tick_upper,
             state.tick,
             State.fee_growth_globals(state)
           ),
         {:ok, position, fees} <-
           update_position(
             state.version,
             Map.get(state.positions, key, %Position{}),
             liquidity_delta,
             fee_growth_inside
           ),
         ticks = clear_ticks(ticks, liquidity_delta, flipped_lower, tick_lower),
         ticks = clear_ticks(ticks, liquidity_delta, flipped_upper, tick_upper),
         {:ok, amount_0, amount_1, liquidity} <-
           principal(state, tick_lower, tick_upper, liquidity_delta),
         {:ok, position} <- settle_modify(state.version, position, amount_0, amount_1, fees) do
      {fees_0, fees_1} = fees

      state = %{
        state
        | ticks: ticks,
          tick_bitmap: bitmap,
          liquidity: liquidity,
          positions: put_position(state.positions, key, position)
      }

      {:ok, state,
       %{
         amount_0: amount_0,
         amount_1: amount_1,
         fees_0: fees_0,
         fees_1: fees_1,
         position: position,
         flipped_lower: flipped_lower,
         flipped_upper: flipped_upper
       }}
    end
  end

  def modify_liquidity(state, _owner, tick_lower, tick_upper, liquidity_delta, opts) do
    argument_error([
      {match?(%State{}, state), :invalid_state},
      {is_integer(tick_lower) and is_integer(tick_upper), :invalid_tick},
      {is_integer(liquidity_delta), :invalid_amount},
      {Keyword.keyword?(opts), :invalid_argument}
    ])
  end

  @doc """
  Pays out up to the requested amounts of `owner`'s V3 position's
  `tokens_owed_*` (`collect`). Returns the new state and the amounts paid out
  (`t:collect_result/0`). Requests are `uint128`s.

  V4 positions owe nothing: their fees are paid by every
  `modify_liquidity/6`, so collecting is a zero-delta modify. On a V4 pool this
  returns `{:error, :unsupported_for_version}`.
  """
  @spec collect(
          State.t(),
          Position.owner(),
          integer(),
          integer(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          {:ok, State.t(), collect_result()}
          | {:error, :pool_not_initialized | :unsupported_for_version | argument_error()}
  def collect(state, owner, tick_lower, tick_upper, amount_0_requested, amount_1_requested)

  def collect(
        %State{} = state,
        owner,
        tick_lower,
        tick_upper,
        amount_0_requested,
        amount_1_requested
      )
      when is_integer(tick_lower) and is_integer(tick_upper) and
             amount_0_requested in 0..@uint128_max and amount_1_requested in 0..@uint128_max do
    cond do
      state.version != :v3 ->
        {:error, :unsupported_for_version}

      not State.initialized?(state) ->
        {:error, :pool_not_initialized}

      true ->
        key = {owner, tick_lower, tick_upper, Position.zero_salt()}
        position = Map.get(state.positions, key, %Position{})
        amount_0 = min(amount_0_requested, position.tokens_owed_0)
        amount_1 = min(amount_1_requested, position.tokens_owed_1)

        position = %{
          position
          | tokens_owed_0: position.tokens_owed_0 - amount_0,
            tokens_owed_1: position.tokens_owed_1 - amount_1
        }

        {:ok, %{state | positions: put_position(state.positions, key, position)},
         %{collected_0: amount_0, collected_1: amount_1}}
    end
  end

  def collect(state, _owner, tick_lower, tick_upper, amount_0_requested, amount_1_requested) do
    argument_error([
      {match?(%State{}, state), :invalid_state},
      {is_integer(tick_lower) and is_integer(tick_upper), :invalid_tick},
      {uint128?(amount_0_requested) and uint128?(amount_1_requested), :invalid_amount}
    ])
  end

  @doc """
  Fee growth per unit of liquidity inside `[tick_lower, tick_upper)` at the
  pool's current tick and globals (`getFeeGrowthInside`), as
  `{:ok, {token0, token1}}`. Like the contract, it does not check the ticks'
  order or bounds.
  """
  @spec fee_growth_inside(State.t(), integer(), integer()) ::
          {:ok, Tick.fee_growth()} | {:error, :invalid_state | :invalid_tick}
  def fee_growth_inside(%State{} = state, tick_lower, tick_upper)
      when is_integer(tick_lower) and is_integer(tick_upper) do
    {:ok,
     Tick.fee_growth_inside(
       state.ticks,
       tick_lower,
       tick_upper,
       state.tick,
       State.fee_growth_globals(state)
     )}
  end

  def fee_growth_inside(state, _tick_lower, _tick_upper) do
    argument_error([{match?(%State{}, state), :invalid_state}, {false, :invalid_tick}])
  end

  defp check_opts(opts) do
    if Keyword.keyword?(opts), do: :ok, else: {:error, :invalid_argument}
  end

  # V3 positions have no salt: only the zero salt is accepted there.
  defp position_salt(version, opts) do
    case Keyword.get(opts, :salt, Position.zero_salt()) do
      <<_::256>> = salt when version == :v4 -> {:ok, salt}
      <<0::256>> = salt -> {:ok, salt}
      <<_::256>> -> {:error, :unsupported_for_version}
      _salt -> {:error, :invalid_salt}
    end
  end

  # An empty position reads the same as unset storage, so it is not stored.
  defp put_position(positions, key, position) do
    if Position.empty?(position),
      do: Map.delete(positions, key),
      else: Map.put(positions, key, position)
  end

  defp check_initialized(state) do
    if State.initialized?(state), do: :ok, else: {:error, :pool_not_initialized}
  end

  # V3 `mint`/`burn` take a `uint128` amount and convert it with
  # `int256(amount).toInt128()`; V4 converts an `int256` delta with `toInt128`.
  defp check_liquidity_delta(:v3, delta) when delta > -(1 <<< 127) and delta <= @int128_max,
    do: :ok

  defp check_liquidity_delta(:v4, delta) when delta >= @int128_min and delta <= @int128_max,
    do: :ok

  defp check_liquidity_delta(_version, _delta), do: {:error, :safe_cast_overflow}

  defp check_ticks(tick_lower, tick_upper) do
    cond do
      tick_lower >= tick_upper -> {:error, :ticks_misordered}
      tick_lower < @min_tick -> {:error, :tick_lower_out_of_bounds}
      tick_upper > @max_tick -> {:error, :tick_upper_out_of_bounds}
      true -> :ok
    end
  end

  defp update_ticks(state, _tick_lower, _tick_upper, 0), do: {:ok, state.ticks, false, false}

  defp update_ticks(%State{version: :v3} = state, tick_lower, tick_upper, delta) do
    globals = State.fee_growth_globals(state)
    max = Tick.max_liquidity_per_tick(:v3, state.tick_spacing)

    with {:ok, ticks, flipped_lower, _} <-
           Tick.update(state.ticks, tick_lower, state.tick, delta, globals, false, max),
         {:ok, ticks, flipped_upper, _} <-
           Tick.update(ticks, tick_upper, state.tick, delta, globals, true, max) do
      {:ok, ticks, flipped_lower, flipped_upper}
    end
  end

  defp update_ticks(%State{version: :v4} = state, tick_lower, tick_upper, delta) do
    globals = State.fee_growth_globals(state)
    max = Tick.max_liquidity_per_tick(:v4, state.tick_spacing)

    with {:ok, ticks, flipped_lower, gross_lower} <-
           Tick.update(state.ticks, tick_lower, state.tick, delta, globals, false),
         {:ok, ticks, flipped_upper, gross_upper} <-
           Tick.update(ticks, tick_upper, state.tick, delta, globals, true) do
      if delta >= 0 and (gross_lower > max or gross_upper > max),
        do: {:error, :tick_liquidity_overflow},
        else: {:ok, ticks, flipped_lower, flipped_upper}
    end
  end

  defp flip_ticks(state, flips) do
    Enum.reduce_while(flips, {:ok, state.tick_bitmap}, fn
      {false, _tick}, acc ->
        {:cont, acc}

      {true, tick}, {:ok, bitmap} ->
        case Bitmap.flip_tick(bitmap, tick, state.tick_spacing) do
          {:ok, _} = ok -> {:cont, ok}
          error -> {:halt, error}
        end
    end)
  end

  defp clear_ticks(ticks, delta, true, tick) when delta < 0, do: Tick.clear(ticks, tick)
  defp clear_ticks(ticks, _delta, _flipped, _tick), do: ticks

  defp update_position(version, %Position{} = position, delta, {inside_0, inside_1}) do
    liquidity = position.liquidity

    with {:ok, liquidity_next} <- next_position_liquidity(liquidity, delta) do
      fees_0 =
        div(
          FullMath.sub_u256(inside_0, position.fee_growth_inside_0_last_x128) * liquidity,
          @q128
        )

      fees_1 =
        div(
          FullMath.sub_u256(inside_1, position.fee_growth_inside_1_last_x128) * liquidity,
          @q128
        )

      position = %{
        position
        | liquidity: liquidity_next,
          fee_growth_inside_0_last_x128: inside_0,
          fee_growth_inside_1_last_x128: inside_1
      }

      position_fees(version, position, fees_0, fees_1)
    end
  end

  defp next_position_liquidity(0, 0), do: {:error, :cannot_update_empty_position}
  defp next_position_liquidity(liquidity, 0), do: {:ok, liquidity}
  defp next_position_liquidity(liquidity, delta), do: LiquidityMath.add_delta(liquidity, delta)

  # V3 truncates each fee to uint128 and adds it to tokens owed, wrapping.
  defp position_fees(:v3, position, fees_0, fees_1) do
    fees_0 = fees_0 &&& @uint128_max
    fees_1 = fees_1 &&& @uint128_max

    position =
      if fees_0 > 0 or fees_1 > 0 do
        %{
          position
          | tokens_owed_0: position.tokens_owed_0 + fees_0 &&& @uint128_max,
            tokens_owed_1: position.tokens_owed_1 + fees_1 &&& @uint128_max
        }
      else
        position
      end

    {:ok, position, {fees_0, fees_1}}
  end

  # V4 returns the fees as a BalanceDelta: `feesOwed.toInt128()`.
  defp position_fees(:v4, position, fees_0, fees_1) do
    if fees_0 > @int128_max or fees_1 > @int128_max,
      do: {:error, :safe_cast_overflow},
      else: {:ok, position, {fees_0, fees_1}}
  end

  defp principal(state, _tick_lower, _tick_upper, 0), do: {:ok, 0, 0, state.liquidity}

  # Range membership uses the stored tick, not one derived from the price: the
  # two differ after a downward swap that ends exactly on a tick.
  defp principal(state, tick_lower, tick_upper, delta) do
    position =
      cond do
        state.tick < tick_lower -> :below
        state.tick < tick_upper -> :inside
        true -> :above
      end

    with {:ok, sqrt_lower} <- TickMath.sqrt_ratio_at_tick(tick_lower),
         {:ok, sqrt_upper} <- TickMath.sqrt_ratio_at_tick(tick_upper),
         {:ok, amount_0, amount_1} <-
           principal_amounts(position, state.sqrt_price_x96, sqrt_lower, sqrt_upper, delta),
         :ok <- check_principal(state.version, amount_0, amount_1),
         {:ok, liquidity} <-
           if(position == :inside,
             do: LiquidityMath.add_delta(state.liquidity, delta),
             else: {:ok, state.liquidity}
           ) do
      {:ok, amount_0, amount_1, liquidity}
    end
  end

  # Below the range: only token0, which becomes valuable as the price rises
  # into it. Above: only token1.
  defp principal_amounts(:below, _sqrt_price, sqrt_lower, sqrt_upper, delta) do
    with {:ok, amount_0} <- SqrtPriceMath.get_amount_0_delta(sqrt_lower, sqrt_upper, delta) do
      {:ok, amount_0, 0}
    end
  end

  defp principal_amounts(:inside, sqrt_price, sqrt_lower, sqrt_upper, delta) do
    with {:ok, amount_0} <- SqrtPriceMath.get_amount_0_delta(sqrt_price, sqrt_upper, delta) do
      {:ok, amount_0, SqrtPriceMath.get_amount_1_delta(sqrt_lower, sqrt_price, delta)}
    end
  end

  defp principal_amounts(:above, _sqrt_price, sqrt_lower, sqrt_upper, delta),
    do: {:ok, 0, SqrtPriceMath.get_amount_1_delta(sqrt_lower, sqrt_upper, delta)}

  # V4 casts the caller's amounts (the negation of the pool's) to int128.
  defp check_principal(:v4, amount_0, amount_1) do
    if int128?(-amount_0) and int128?(-amount_1), do: :ok, else: {:error, :safe_cast_overflow}
  end

  defp check_principal(:v3, _amount_0, _amount_1), do: :ok

  # V3 `burn` adds the principal it removed to tokens owed (truncated to
  # uint128, wrapping); V4's PoolManager adds principal and fees into one
  # int128 BalanceDelta.
  defp settle_modify(:v3, %Position{} = position, amount_0, amount_1, _fees)
       when amount_0 < 0 or amount_1 < 0 do
    {:ok,
     %{
       position
       | tokens_owed_0: position.tokens_owed_0 + (-amount_0 &&& @uint128_max) &&& @uint128_max,
         tokens_owed_1: position.tokens_owed_1 + (-amount_1 &&& @uint128_max) &&& @uint128_max
     }}
  end

  defp settle_modify(:v4, position, amount_0, amount_1, {fees_0, fees_1}) do
    if int128?(fees_0 - amount_0) and int128?(fees_1 - amount_1),
      do: {:ok, position},
      else: {:error, :safe_cast_overflow}
  end

  defp settle_modify(_version, position, _amount_0, _amount_1, _fees), do: {:ok, position}

  # ---------------------------------------------------------------------------
  # Swap
  # ---------------------------------------------------------------------------

  @doc """
  Swaps against the pool: V3 `swap`, V4 `PoolManager.swap` without hooks.

  `amount_specified` is `{:exact_in, amount}` or `{:exact_out, amount}`.
  Options:

    * `:sqrt_price_limit_x96` — the price the swap may not pass. Defaults to
      the extreme the periphery uses for "no limit": `MIN_SQRT_PRICE + 1` for
      zero-for-one, `MAX_SQRT_PRICE - 1` otherwise;
    * `:lp_fee_override` — V4 dynamic-fee pools only, and required there: the
      LP fee in pips for this swap (a hook's `beforeSwap` override, or the
      pool's current dynamic fee, which `Uniswap.Pool.State` does not hold).

  The swap stops when the amount is used up or the price reaches the limit; an
  exact-output swap may return less than asked for. Returns the new state and
  `swap_result/0`, with every step of the loop as a `Uniswap.Pool.Step`.
  """
  @spec swap(State.t(), boolean(), amount_specified(), keyword()) ::
          {:ok, State.t(), swap_result()} | {:error, atom()}
  def swap(state, zero_for_one, amount_specified, opts \\ [])

  def swap(%State{} = state, zero_for_one, amount_specified, opts) do
    with :ok <- check_direction(zero_for_one),
         {:ok, mode, amount} <- swap_amount(amount_specified),
         :ok <- check_opts(opts),
         {:ok, limit} <- swap_limit(opts, zero_for_one),
         {:ok, lp_fee_override} <- lp_fee_override(opts),
         amount_specified = native_amount(state.version, mode, amount),
         :ok <- check_amount_specified(amount_specified),
         :ok <- check_initialized(state),
         {:ok, swap_fee} <- swap_fee(state, zero_for_one, mode, lp_fee_override),
         :ok <- check_price_limit(state, zero_for_one, limit) do
      run_swap(state, zero_for_one, mode, amount_specified, limit, swap_fee)
    end
  end

  def swap(_state, _zero_for_one, _amount_specified, _opts), do: {:error, :invalid_state}

  @doc """
  The next step boundary of a swap from `tick`: the next initialized tick in
  the current bitmap word in the swap's direction, or the word's last tick,
  clamped to `[MIN_TICK, MAX_TICK]`.

  Returns `{:ok, {tick_next, initialized?, sqrt_price_next_x96}}`.
  """
  @spec next_tick_boundary(State.t(), integer(), boolean()) ::
          {:ok, {integer(), boolean(), non_neg_integer()}}
          | {:error, :invalid_state | :invalid_tick | :invalid_direction}
  def next_tick_boundary(%State{} = state, tick, zero_for_one)
      when is_integer(tick) and is_boolean(zero_for_one),
      do: {:ok, tick_boundary(state, tick, zero_for_one)}

  def next_tick_boundary(state, tick, zero_for_one) do
    argument_error([
      {match?(%State{}, state), :invalid_state},
      {is_integer(tick), :invalid_tick},
      {is_boolean(zero_for_one), :invalid_direction}
    ])
  end

  defp tick_boundary(state, tick, zero_for_one) do
    {tick_next, initialized?} =
      Bitmap.next_initialized_tick_within_one_word(
        state.tick_bitmap,
        tick,
        state.tick_spacing,
        zero_for_one
      )

    tick_next = tick_next |> max(@min_tick) |> min(@max_tick)
    {:ok, sqrt_price_next} = TickMath.sqrt_ratio_at_tick(tick_next)
    {tick_next, initialized?, sqrt_price_next}
  end

  @doc """
  Splits one step's fee into `{:ok, {lp_fee_amount, protocol_fee_amount}}`
  with the pool's protocol fee for the swap's direction.

  V3: the protocol takes `fee_amount div fee_protocol` when the denominator is
  set. V4: see `Uniswap.V4.ProtocolFee.split_step_fee/4`; `swap_fee` is the
  total fee the step used (the `Swap` event's `fee`).
  """
  @spec split_step_fee(
          State.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          {:ok, {non_neg_integer(), non_neg_integer()}}
          | {:error, :invalid_state | :invalid_direction | :invalid_lp_fee | :invalid_amount}
  def split_step_fee(%State{} = state, zero_for_one, swap_fee, amount_in, fee_amount)
      when is_boolean(zero_for_one) and swap_fee in 0..@max_lp_fee and
             amount_in in 0..@uint256_max and fee_amount in 0..@uint256_max,
      do: {:ok, step_fee_split(state, zero_for_one, swap_fee, amount_in, fee_amount)}

  def split_step_fee(state, zero_for_one, swap_fee, amount_in, fee_amount) do
    argument_error([
      {match?(%State{}, state), :invalid_state},
      {is_boolean(zero_for_one), :invalid_direction},
      {swap_fee in 0..@max_lp_fee, :invalid_lp_fee},
      {amount_in in 0..@uint256_max and fee_amount in 0..@uint256_max, :invalid_amount}
    ])
  end

  defp step_fee_split(state, zero_for_one, swap_fee, amount_in, fee_amount) do
    protocol_fee = directional_protocol_fee(state, zero_for_one)

    case state.version do
      :v3 when protocol_fee > 0 ->
        delta = div(fee_amount, protocol_fee)
        {fee_amount - delta, delta}

      :v3 ->
        {fee_amount, 0}

      :v4 ->
        ProtocolFee.split_step_fee(amount_in, fee_amount, protocol_fee, swap_fee)
    end
  end

  @doc """
  The fee-growth increment of an LP fee over `liquidity`:
  `fee * 2^128 div liquidity`. V3 uses `FullMath.mulDiv`, which reverts when
  the result does not fit; V4 uses an unchecked `simpleMulDiv`. Zero
  liquidity divides by zero in both.
  """
  @spec fee_growth_increment(:v3 | :v4, non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()}
          | {:error, FullMath.error() | :invalid_argument | :invalid_amount}
  def fee_growth_increment(_version, fee_amount, 0) when fee_amount in 0..@uint256_max,
    do: {:error, :division_by_zero}

  def fee_growth_increment(:v3, fee_amount, liquidity)
      when fee_amount in 0..@uint256_max and liquidity in 1..@uint128_max,
      do: FullMath.mul_div(fee_amount, @q128, liquidity)

  def fee_growth_increment(:v4, fee_amount, liquidity)
      when fee_amount in 0..@uint256_max and liquidity in 1..@uint128_max,
      do: {:ok, div(FullMath.mul_u256(fee_amount, @q128), liquidity)}

  def fee_growth_increment(version, _fee_amount, _liquidity) when version in [:v3, :v4],
    do: {:error, :invalid_amount}

  def fee_growth_increment(_version, _fee_amount, _liquidity), do: {:error, :invalid_argument}

  defp check_direction(zero_for_one) when is_boolean(zero_for_one), do: :ok
  defp check_direction(_zero_for_one), do: {:error, :invalid_direction}

  defp swap_amount({mode, amount})
       when mode in [:exact_in, :exact_out] and is_integer(amount) and amount >= 0,
       do: {:ok, mode, amount}

  defp swap_amount({mode, _amount}) when mode in [:exact_in, :exact_out],
    do: {:error, :invalid_amount}

  defp swap_amount(_amount_specified), do: {:error, :invalid_swap_mode}

  defp swap_limit(opts, zero_for_one) do
    case Keyword.get(opts, :sqrt_price_limit_x96, default_limit(zero_for_one)) do
      limit when is_integer(limit) -> {:ok, limit}
      _limit -> {:error, :invalid_sqrt_price}
    end
  end

  defp lp_fee_override(opts) do
    case Keyword.get(opts, :lp_fee_override) do
      nil -> {:ok, nil}
      fee when is_integer(fee) and fee >= 0 -> {:ok, fee}
      _fee -> {:error, :invalid_lp_fee}
    end
  end

  defp default_limit(true), do: @min_sqrt_price + 1
  defp default_limit(false), do: @max_sqrt_price - 1

  defp native_amount(:v3, :exact_in, amount), do: amount
  defp native_amount(:v3, :exact_out, amount), do: -amount
  defp native_amount(:v4, :exact_in, amount), do: -amount
  defp native_amount(:v4, :exact_out, amount), do: amount

  defp check_amount_specified(0), do: {:error, :amount_specified_zero}

  defp check_amount_specified(amount) when amount < @int256_min or amount > @int256_max,
    do: {:error, :safe_cast_overflow}

  defp check_amount_specified(_amount), do: :ok

  defp swap_fee(%State{version: :v3}, _zero_for_one, _mode, nil), do: {:ok, nil}

  defp swap_fee(%State{version: :v3}, _zero_for_one, _mode, _override),
    do: {:error, :lp_fee_override_not_allowed}

  defp swap_fee(%State{version: :v4} = state, zero_for_one, mode, override) do
    with {:ok, lp_fee} <- v4_lp_fee(state, override) do
      protocol_fee = directional_protocol_fee(state, zero_for_one)

      swap_fee =
        if protocol_fee == 0,
          do: lp_fee,
          else: ProtocolFee.calculate_swap_fee(protocol_fee, lp_fee)

      if swap_fee >= @max_lp_fee and mode == :exact_out,
        do: {:error, :invalid_fee_for_exact_out},
        else: {:ok, swap_fee}
    end
  end

  defp v4_lp_fee(state, nil) do
    if State.dynamic_fee?(state), do: {:error, :dynamic_fee_not_supported}, else: {:ok, state.fee}
  end

  defp v4_lp_fee(state, override) do
    cond do
      not State.dynamic_fee?(state) -> {:error, :lp_fee_override_not_allowed}
      override > @max_lp_fee -> {:error, :lp_fee_too_large}
      true -> {:ok, override}
    end
  end

  defp directional_protocol_fee(%State{protocol_fee: {fee, _}}, true), do: fee
  defp directional_protocol_fee(%State{protocol_fee: {_, fee}}, false), do: fee

  defp check_price_limit(state, true, limit) do
    cond do
      limit >= state.sqrt_price_x96 -> {:error, :price_limit_already_exceeded}
      limit <= @min_sqrt_price -> {:error, :price_limit_out_of_bounds}
      true -> :ok
    end
  end

  defp check_price_limit(state, false, limit) do
    cond do
      limit <= state.sqrt_price_x96 -> {:error, :price_limit_already_exceeded}
      limit >= @max_sqrt_price -> {:error, :price_limit_out_of_bounds}
      true -> :ok
    end
  end

  defp run_swap(state, zero_for_one, mode, amount_specified, limit, swap_fee) do
    {fee_growth, other_fee_growth} =
      if zero_for_one,
        do: {state.fee_growth_global_0_x128, state.fee_growth_global_1_x128},
        else: {state.fee_growth_global_1_x128, state.fee_growth_global_0_x128}

    swap = %{
      state: state,
      zero_for_one: zero_for_one,
      exact_in: mode == :exact_in,
      limit: limit,
      fee_pips: swap_fee || state.fee,
      protocol_fee: directional_protocol_fee(state, zero_for_one),
      other_fee_growth: other_fee_growth
    }

    acc = %{
      remaining: amount_specified,
      calculated: 0,
      sqrt_price: state.sqrt_price_x96,
      tick: state.tick,
      liquidity: state.liquidity,
      fee_growth: fee_growth,
      protocol: 0,
      ticks: state.ticks,
      steps: []
    }

    with {:ok, acc} <- swap_loop(swap, acc),
         {:ok, amount_0, amount_1} <- swap_amounts(swap, amount_specified, acc) do
      state = %{
        state
        | sqrt_price_x96: acc.sqrt_price,
          tick: acc.tick,
          liquidity: acc.liquidity,
          ticks: acc.ticks
      }

      state =
        if zero_for_one,
          do: %{state | fee_growth_global_0_x128: acc.fee_growth},
          else: %{state | fee_growth_global_1_x128: acc.fee_growth}

      [last | rest] = acc.steps

      {:ok, state,
       %{
         amount_0: amount_0,
         amount_1: amount_1,
         swap_fee: swap.fee_pips,
         protocol_fee_amount: acc.protocol,
         steps: Enum.reverse([%{last | terminal?: true} | rest])
       }}
    end
  end

  defp swap_loop(swap, acc) do
    if acc.remaining == 0 or acc.sqrt_price == swap.limit do
      {:ok, acc}
    else
      with {:ok, acc} <- swap_step(swap, acc), do: swap_loop(swap, acc)
    end
  end

  defp swap_step(swap, acc) do
    %{state: state, zero_for_one: zero_for_one} = swap
    start = acc.sqrt_price
    {tick_next, initialized?, sqrt_price_next} = tick_boundary(state, acc.tick, zero_for_one)
    target = SwapMath.get_sqrt_price_target(zero_for_one, sqrt_price_next, swap.limit)

    with {:ok, {sqrt_price, amount_in, amount_out, fee_amount}} <-
           SwapMath.compute_swap_step(
             state.version,
             start,
             target,
             acc.liquidity,
             acc.remaining,
             swap.fee_pips
           ),
         {:ok, remaining, calculated} <-
           account_step(state.version, swap.exact_in, acc, amount_in, amount_out, fee_amount),
         {lp_fee, protocol_cut} =
           step_fee_split(state, zero_for_one, swap.fee_pips, amount_in, fee_amount),
         {:ok, fee_growth} <-
           accrue_fee_growth(state.version, acc.fee_growth, lp_fee, acc.liquidity),
         {:ok, ticks, liquidity, tick, crossed} <-
           move_tick(
             swap,
             acc,
             sqrt_price,
             start,
             tick_next,
             initialized?,
             sqrt_price_next,
             fee_growth
           ) do
      step = %Step{
        sqrt_price_start_x96: start,
        sqrt_price_end_x96: sqrt_price,
        tick_next: tick_next,
        tick_end: tick,
        liquidity: acc.liquidity,
        zero_for_one: zero_for_one,
        amount_in: amount_in,
        amount_out: amount_out,
        lp_fee_amount: lp_fee,
        protocol_fee_amount: protocol_cut,
        fee_growth_global_x128: fee_growth,
        crossed_tick: crossed
      }

      {:ok,
       %{
         acc
         | remaining: remaining,
           calculated: calculated,
           sqrt_price: sqrt_price,
           tick: tick,
           liquidity: liquidity,
           fee_growth: fee_growth,
           protocol: add_protocol(state.version, acc.protocol, protocol_cut),
           ticks: ticks,
           steps: [step | acc.steps]
       }}
    end
  end

  # V3 (Solidity 0.7): `remaining` changes unchecked; `calculated` through
  # LowGasSafeMath. `amountIn + feeAmount` is an unchecked uint256 sum.
  defp account_step(:v3, true, acc, amount_in, amount_out, fee_amount) do
    with {:ok, consumed} <- to_int256(FullMath.add_u256(amount_in, fee_amount)),
         {:ok, out} <- to_int256(amount_out),
         {:ok, calculated} <- checked_int256(acc.calculated - out) do
      {:ok, wrap_int256(acc.remaining - consumed), calculated}
    end
  end

  defp account_step(:v3, false, acc, amount_in, amount_out, fee_amount) do
    with {:ok, out} <- to_int256(amount_out),
         {:ok, paid} <- to_int256(FullMath.add_u256(amount_in, fee_amount)),
         {:ok, calculated} <- checked_int256(acc.calculated + paid) do
      {:ok, wrap_int256(acc.remaining + out), calculated}
    end
  end

  # V4 (Solidity 0.8): `remaining` changes in an `unchecked` block, so does the
  # exact-input `amountIn + feeAmount`; `calculated` is checked.
  defp account_step(:v4, true, acc, amount_in, amount_out, fee_amount) do
    with {:ok, consumed} <- to_int256(FullMath.add_u256(amount_in, fee_amount)),
         {:ok, out} <- to_int256(amount_out),
         {:ok, calculated} <- checked_int256(acc.calculated + out) do
      {:ok, wrap_int256(acc.remaining + consumed), calculated}
    end
  end

  defp account_step(:v4, false, acc, amount_in, amount_out, fee_amount) do
    with {:ok, out} <- to_int256(amount_out),
         {:ok, paid} <- checked_uint256(amount_in + fee_amount),
         {:ok, paid} <- to_int256(paid),
         {:ok, calculated} <- checked_int256(acc.calculated - paid) do
      {:ok, wrap_int256(acc.remaining - out), calculated}
    end
  end

  # V3 sums the protocol cut in a uint128 (`state.protocolFee += uint128(delta)`);
  # V4 in an unchecked uint256.
  defp add_protocol(:v3, total, delta), do: total + (delta &&& @uint128_max) &&& @uint128_max
  defp add_protocol(:v4, total, delta), do: FullMath.add_u256(total, delta)

  defp accrue_fee_growth(_version, fee_growth, _lp_fee, 0), do: {:ok, fee_growth}

  defp accrue_fee_growth(version, fee_growth, lp_fee, liquidity) do
    with {:ok, increment} <- fee_growth_increment(version, lp_fee, liquidity) do
      {:ok, FullMath.add_u256(fee_growth, increment)}
    end
  end

  # Reached the boundary: cross it if initialized, then set the tick (one
  # below the boundary when moving down). Moved within the range: recompute the
  # tick from the price. Did not move: keep the tick.
  defp move_tick(swap, acc, sqrt_price, _start, tick_next, initialized?, sqrt_price, fee_growth) do
    zero_for_one = swap.zero_for_one
    tick = if zero_for_one, do: tick_next - 1, else: tick_next

    if initialized? do
      globals =
        if zero_for_one,
          do: {fee_growth, swap.other_fee_growth},
          else: {swap.other_fee_growth, fee_growth}

      {ticks, liquidity_net} = Tick.cross(acc.ticks, tick_next, globals)
      liquidity_net = if zero_for_one, do: negate_int128(liquidity_net), else: liquidity_net

      with {:ok, liquidity} <- LiquidityMath.add_delta(acc.liquidity, liquidity_net) do
        {:ok, ticks, liquidity, tick, tick_next}
      end
    else
      {:ok, acc.ticks, acc.liquidity, tick, nil}
    end
  end

  defp move_tick(_swap, acc, start, start, _tick_next, _initialized?, _sqrt_next, _fee_growth),
    do: {:ok, acc.ticks, acc.liquidity, acc.tick, nil}

  defp move_tick(_swap, acc, sqrt_price, _start, _tick_next, _initialized?, _sqrt_next, _fg) do
    case TickMath.tick_at_sqrt_ratio(sqrt_price) do
      {:ok, tick} -> {:ok, acc.ticks, acc.liquidity, tick, nil}
      {:error, :invalid_sqrt_ratio} -> {:error, :invalid_sqrt_price}
    end
  end

  # V3: `zeroForOne == exactInput ? (specified - remaining, calculated) :
  # (calculated, specified - remaining)`, unchecked int256.
  defp swap_amounts(%{state: %State{version: :v3}} = swap, amount_specified, acc) do
    used = wrap_int256(amount_specified - acc.remaining)

    if swap.zero_for_one == swap.exact_in,
      do: {:ok, used, acc.calculated},
      else: {:ok, acc.calculated, used}
  end

  # V4 builds the caller's BalanceDelta with `toInt128`; the pool's side is
  # its negation.
  defp swap_amounts(%{state: %State{version: :v4}} = swap, amount_specified, acc) do
    used = wrap_int256(amount_specified - acc.remaining)

    {caller_0, caller_1} =
      if swap.zero_for_one != amount_specified < 0,
        do: {acc.calculated, used},
        else: {used, acc.calculated}

    if int128?(caller_0) and int128?(caller_1),
      do: {:ok, -caller_0, -caller_1},
      else: {:error, :safe_cast_overflow}
  end

  # ---------------------------------------------------------------------------
  # Donate and flash
  # ---------------------------------------------------------------------------

  @doc """
  Donates `amount_0` and `amount_1` to the in-range liquidity (V4 `donate`):
  each is added to its fee-growth global as `amount * 2^128 div liquidity`.
  Returns the new state and the amounts paid in (`t:donate_result/0`).
  Amounts are `uint256`s; above `int128` they revert as on chain.
  """
  @spec donate(State.t(), non_neg_integer(), non_neg_integer()) ::
          {:ok, State.t(), donate_result()}
          | {:error,
             :unsupported_for_version
             | :pool_not_initialized
             | :no_liquidity_to_receive_fees
             | :safe_cast_overflow
             | :invalid_state
             | :invalid_amount}
  def donate(%State{} = state, amount_0, amount_1)
      when amount_0 in 0..@uint256_max and amount_1 in 0..@uint256_max do
    cond do
      state.version != :v4 ->
        {:error, :unsupported_for_version}

      not State.initialized?(state) ->
        {:error, :pool_not_initialized}

      state.liquidity == 0 ->
        {:error, :no_liquidity_to_receive_fees}

      amount_0 > @int128_max or amount_1 > @int128_max ->
        {:error, :safe_cast_overflow}

      true ->
        {:ok, donate_fee_growth(state, amount_0, amount_1),
         %{amount_0: amount_0, amount_1: amount_1}}
    end
  end

  def donate(state, _amount_0, _amount_1) do
    argument_error([{match?(%State{}, state), :invalid_state}, {false, :invalid_amount}])
  end

  defp donate_fee_growth(state, amount_0, amount_1) do
    {:ok, increment_0} = fee_growth_increment(:v4, amount_0, state.liquidity)
    {:ok, increment_1} = fee_growth_increment(:v4, amount_1, state.liquidity)

    %{
      state
      | fee_growth_global_0_x128: FullMath.add_u256(state.fee_growth_global_0_x128, increment_0),
        fee_growth_global_1_x128: FullMath.add_u256(state.fee_growth_global_1_x128, increment_1)
    }
  end

  @doc """
  Accrues a V3 flash loan's fees (`flash`): `amount_0` and `amount_1` were
  lent, `paid_0` and `paid_1` came back on top. Each payment must cover the fee
  `ceil(amount * fee / 1e6)`; the protocol takes `paid div fee_protocol` when
  set, and the rest goes to the in-range liquidity's fee growth.

  Returns the new state, the payments and the protocol's cut of them
  (`t:flash_result/0`). Amounts are `uint256`s.
  """
  @spec flash(
          State.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          {:ok, State.t(), flash_result()} | {:error, atom()}
  def flash(%State{} = state, amount_0, amount_1, paid_0, paid_1)
      when amount_0 in 0..@uint256_max and amount_1 in 0..@uint256_max and
             paid_0 in 0..@uint256_max and paid_1 in 0..@uint256_max do
    {fee_protocol_0, fee_protocol_1} = state.protocol_fee

    with :ok <- check_flash(state),
         {:ok, fee_0} <- FullMath.mul_div_rounding_up(amount_0, state.fee, @pips_denominator),
         {:ok, fee_1} <- FullMath.mul_div_rounding_up(amount_1, state.fee, @pips_denominator),
         :ok <- check_flash_paid(paid_0, fee_0),
         :ok <- check_flash_paid(paid_1, fee_1),
         {:ok, growth_0, protocol_0} <-
           flash_fee_growth(
             state.fee_growth_global_0_x128,
             paid_0,
             fee_protocol_0,
             state.liquidity
           ),
         {:ok, growth_1, protocol_1} <-
           flash_fee_growth(
             state.fee_growth_global_1_x128,
             paid_1,
             fee_protocol_1,
             state.liquidity
           ) do
      {:ok, %{state | fee_growth_global_0_x128: growth_0, fee_growth_global_1_x128: growth_1},
       %{
         amount_0: paid_0,
         amount_1: paid_1,
         protocol_fee_0: protocol_0,
         protocol_fee_1: protocol_1
       }}
    end
  end

  def flash(state, _amount_0, _amount_1, _paid_0, _paid_1) do
    argument_error([{match?(%State{}, state), :invalid_state}, {false, :invalid_amount}])
  end

  defp check_flash(%State{version: :v4}), do: {:error, :unsupported_for_version}

  defp check_flash(state) do
    cond do
      not State.initialized?(state) -> {:error, :pool_not_initialized}
      state.liquidity == 0 -> {:error, :no_liquidity_to_receive_fees}
      true -> :ok
    end
  end

  defp check_flash_paid(paid, fee) when paid >= fee, do: :ok
  defp check_flash_paid(_paid, _fee), do: {:error, :flash_fee_not_paid}

  defp flash_fee_growth(fee_growth, 0, _fee_protocol, _liquidity), do: {:ok, fee_growth, 0}

  defp flash_fee_growth(fee_growth, paid, fee_protocol, liquidity) do
    protocol = if fee_protocol == 0, do: 0, else: div(paid, fee_protocol)

    with {:ok, increment} <- FullMath.mul_div(paid - protocol, @q128, liquidity) do
      {:ok, FullMath.add_u256(fee_growth, increment), protocol &&& @uint128_max}
    end
  end

  # ---------------------------------------------------------------------------
  # Integer helpers
  # ---------------------------------------------------------------------------

  defp int128?(value), do: value >= @int128_min and value <= @int128_max
  defp uint128?(value), do: value in 0..@uint128_max

  # The first failed check of a call outside a function's domain.
  defp argument_error(checks) do
    Enum.find_value(checks, {:error, :invalid_argument}, fn
      {true, _reason} -> nil
      {false, reason} -> {:error, reason}
    end)
  end

  # Unchecked int128 negation: only `type(int128).min` wraps (to itself).
  defp negate_int128(@int128_min), do: @int128_min
  defp negate_int128(value), do: -value

  defp to_int256(value) when value > @int256_max, do: {:error, :safe_cast_overflow}
  defp to_int256(value), do: {:ok, value}

  defp checked_int256(value) when value < @int256_min or value > @int256_max,
    do: {:error, :arithmetic_overflow}

  defp checked_int256(value), do: {:ok, value}

  defp checked_uint256(value) when value > @uint256_max, do: {:error, :arithmetic_overflow}
  defp checked_uint256(value), do: {:ok, value}

  defp wrap_int256(value) do
    value = value &&& @uint256_max
    if value > @int256_max, do: value - (1 <<< 256), else: value
  end
end
