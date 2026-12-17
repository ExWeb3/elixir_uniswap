defmodule Uniswap.Math.SwapMath do
  @moduledoc """
  One step of a swap within a single tick range: `SwapMath.computeSwapStep`.

  v3-core (`contracts/libraries/SwapMath.sol` at `v1.0.0`) and v4-core
  (`src/libraries/SwapMath.sol` at `v4.0.0`) differ, so the version is an
  argument:

    * **Sign of `amount_remaining`.** Each version keeps its own convention.
      V3: positive is exact input, negative exact output. V4: negative is exact
      input, positive exact output.
    * **Exact input that stops short of the target.** V3 recomputes
      `amount_in` from the price it reached; V4 keeps
      `amount_in = floor(remaining * (1e6 - fee) / 1e6)`. Both take the rest of
      the remaining amount as the fee.
    * **Exact output that stops short of the target.** V3 recomputes
      `amount_out` from the price it reached and caps it at the remaining
      amount; V4 sets it to the remaining amount.
    * **A fee of 1,000,000 pips.** V4 accepts it for exact input (the fee of a
      step that reaches its target is then `amount_in`, which is zero). V3
      divides by `1e6 - fee` and reverts with `:division_by_zero`; V3 pools
      cannot have that fee.

  Reverts of the underlying math come back as `{:error, reason}` (see
  `Uniswap.Math.SqrtPriceMath` and `Uniswap.Math.FullMath`).
  """

  import Bitwise

  alias Uniswap.Math.{FullMath, SqrtPriceMath}

  @max_swap_fee 1_000_000
  @uint128_max (1 <<< 128) - 1
  @uint160_max (1 <<< 160) - 1
  @int256_min -(1 <<< 255)
  @int256_max (1 <<< 255) - 1

  @typedoc "A protocol version."
  @type version :: :v3 | :v4

  @typedoc """
  A step's result: `{sqrt_price_next_x96, amount_in, amount_out, fee_amount}`.
  """
  @type step :: {non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer()}

  @typedoc "The reasons a swap step reverts."
  @type error :: SqrtPriceMath.next_price_error() | :invalid_price

  defguardp is_uint160(x) when is_integer(x) and x >= 0 and x <= @uint160_max
  defguardp is_uint128(x) when is_integer(x) and x >= 0 and x <= @uint128_max
  defguardp is_int256(x) when is_integer(x) and x >= @int256_min and x <= @int256_max
  defguardp is_fee(x) when is_integer(x) and x >= 0 and x <= @max_swap_fee

  @doc """
  The maximum swap fee in pips, `1_000_000` (100%).
  """
  @spec max_swap_fee() :: 1_000_000
  def max_swap_fee, do: @max_swap_fee

  @doc """
  The price a step aims for: the next tick's price, or the swap's price limit
  if that is nearer (`SwapMath.getSqrtPriceTarget` in v4-core, inlined in
  v3-core's `UniswapV3Pool.swap`).

  ## Examples

      iex> Uniswap.Math.SwapMath.get_sqrt_price_target(true, 100, 120)
      120

      iex> Uniswap.Math.SwapMath.get_sqrt_price_target(false, 100, 120)
      100
  """
  @spec get_sqrt_price_target(boolean(), non_neg_integer(), non_neg_integer()) ::
          non_neg_integer()
  def get_sqrt_price_target(true, sqrt_price_next, sqrt_price_limit),
    do: max(sqrt_price_next, sqrt_price_limit)

  def get_sqrt_price_target(false, sqrt_price_next, sqrt_price_limit),
    do: min(sqrt_price_next, sqrt_price_limit)

  @doc """
  Computes one swap step from `sqrt_price_current` towards
  `sqrt_price_target` with `liquidity`, consuming at most `amount_remaining`
  (in the version's own sign convention, see the module doc) at `fee_pips`.

  The direction is `zero_for_one` when `sqrt_price_current >= sqrt_price_target`.
  Returns `{:ok, {sqrt_price_next_x96, amount_in, amount_out, fee_amount}}`.
  """
  @spec compute_swap_step(
          version(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          integer(),
          non_neg_integer()
        ) :: {:ok, step()} | {:error, error()}
  def compute_swap_step(
        version,
        sqrt_price_current,
        sqrt_price_target,
        liquidity,
        amount_remaining,
        fee_pips
      )
      when version in [:v3, :v4] and is_uint160(sqrt_price_current) and
             is_uint160(sqrt_price_target) and is_uint128(liquidity) and
             is_int256(amount_remaining) and is_fee(fee_pips) do
    zero_for_one = sqrt_price_current >= sqrt_price_target
    args = {sqrt_price_current, sqrt_price_target, liquidity, zero_for_one, fee_pips}
    step(version, args, amount_remaining)
  end

  defp step(:v3, args, remaining) when remaining >= 0, do: v3_exact_in(args, remaining)
  defp step(:v3, args, remaining), do: v3_exact_out(args, -remaining)
  defp step(:v4, args, remaining) when remaining < 0, do: v4_exact_in(args, -remaining)
  defp step(:v4, args, remaining), do: v4_exact_out(args, remaining)

  # v3-core: exactIn = amountRemaining >= 0.
  defp v3_exact_in({current, target, liquidity, zero_for_one, fee} = args, remaining) do
    with {:ok, remaining_less_fee} <-
           FullMath.mul_div(remaining, @max_swap_fee - fee, @max_swap_fee),
         {:ok, amount_in_to_target} <- amount_in(args, target),
         {:ok, next} <-
           if(remaining_less_fee >= amount_in_to_target,
             do: {:ok, target},
             else:
               SqrtPriceMath.get_next_sqrt_price_from_input(
                 current,
                 liquidity,
                 remaining_less_fee,
                 zero_for_one
               )
           ),
         {:ok, amount_in} <-
           if(next == target, do: {:ok, amount_in_to_target}, else: amount_in(args, next)),
         {:ok, amount_out} <- amount_out(args, next),
         {:ok, fee_amount} <-
           if(next != target,
             do: {:ok, FullMath.sub_u256(remaining, amount_in)},
             else: FullMath.mul_div_rounding_up(amount_in, fee, @max_swap_fee - fee)
           ) do
      {:ok, {next, amount_in, amount_out, fee_amount}}
    end
  end

  # v3-core: exact output, `remaining = uint256(-amountRemaining)`.
  defp v3_exact_out({current, target, liquidity, zero_for_one, fee} = args, remaining) do
    with {:ok, amount_out_to_target} <- amount_out(args, target),
         {:ok, next} <-
           if(remaining >= amount_out_to_target,
             do: {:ok, target},
             else:
               SqrtPriceMath.get_next_sqrt_price_from_output(
                 current,
                 liquidity,
                 remaining,
                 zero_for_one
               )
           ),
         {:ok, amount_in} <- amount_in(args, next),
         {:ok, amount_out} <-
           if(next == target, do: {:ok, amount_out_to_target}, else: amount_out(args, next)),
         amount_out = min(amount_out, remaining),
         {:ok, fee_amount} <- FullMath.mul_div_rounding_up(amount_in, fee, @max_swap_fee - fee) do
      {:ok, {next, amount_in, amount_out, fee_amount}}
    end
  end

  # v4-core: exactIn = amountRemaining < 0, `remaining = uint256(-amountRemaining)`.
  defp v4_exact_in({_, target, _, _, fee} = args, remaining) do
    with {:ok, remaining_less_fee} <-
           FullMath.mul_div(remaining, @max_swap_fee - fee, @max_swap_fee),
         {:ok, amount_in_to_target} <- amount_in(args, target),
         {:ok, {next, amount_in, fee_amount}} <-
           v4_exact_in_amounts(args, remaining, remaining_less_fee, amount_in_to_target),
         {:ok, amount_out} <- amount_out(args, next) do
      {:ok, {next, amount_in, amount_out, fee_amount}}
    end
  end

  defp v4_exact_in_amounts({_, target, _, _, fee}, _remaining, remaining_less_fee, amount_in)
       when remaining_less_fee >= amount_in do
    # `amount_in` is capped by the target price.
    if fee == @max_swap_fee do
      {:ok, {target, amount_in, amount_in}}
    else
      with {:ok, fee_amount} <-
             FullMath.mul_div_rounding_up(amount_in, fee, @max_swap_fee - fee) do
        {:ok, {target, amount_in, fee_amount}}
      end
    end
  end

  defp v4_exact_in_amounts({current, _, liquidity, zero_for_one, _}, remaining, less_fee, _) do
    # Exhaust the remaining amount; the rest of it is the fee.
    with {:ok, next} <-
           SqrtPriceMath.get_next_sqrt_price_from_input(
             current,
             liquidity,
             less_fee,
             zero_for_one
           ) do
      {:ok, {next, less_fee, FullMath.sub_u256(remaining, less_fee)}}
    end
  end

  # v4-core: exact output, `remaining = uint256(amountRemaining)`.
  defp v4_exact_out({_, target, _, _, fee} = args, remaining) do
    with {:ok, amount_out_to_target} <- amount_out(args, target),
         {:ok, {next, amount_out}} <- v4_exact_out_next(args, remaining, amount_out_to_target),
         {:ok, amount_in} <- amount_in(args, next),
         {:ok, fee_amount} <- FullMath.mul_div_rounding_up(amount_in, fee, @max_swap_fee - fee) do
      {:ok, {next, amount_in, amount_out, fee_amount}}
    end
  end

  # Reaches the target if the output allows, else takes exactly `remaining` out.
  defp v4_exact_out_next({_, target, _, _, _}, remaining, amount_out_to_target)
       when remaining >= amount_out_to_target,
       do: {:ok, {target, amount_out_to_target}}

  defp v4_exact_out_next({current, _, liquidity, zero_for_one, _}, remaining, _to_target) do
    with {:ok, next} <-
           SqrtPriceMath.get_next_sqrt_price_from_output(
             current,
             liquidity,
             remaining,
             zero_for_one
           ),
         do: {:ok, {next, remaining}}
  end

  # The input amount, rounded up, to move the price from `current` to `to`.
  defp amount_in({current, _, liquidity, true, _}, to),
    do: SqrtPriceMath.get_amount_0_delta(to, current, liquidity, true)

  defp amount_in({current, _, liquidity, false, _}, to),
    do: {:ok, SqrtPriceMath.get_amount_1_delta(current, to, liquidity, true)}

  # The output amount, rounded down, for moving the price from `current` to `to`.
  defp amount_out({current, _, liquidity, true, _}, to),
    do: {:ok, SqrtPriceMath.get_amount_1_delta(to, current, liquidity, false)}

  defp amount_out({current, _, liquidity, false, _}, to),
    do: SqrtPriceMath.get_amount_0_delta(current, to, liquidity, false)
end
