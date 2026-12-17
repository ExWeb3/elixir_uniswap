defmodule Uniswap.Math.SqrtPriceMath do
  @moduledoc """
  Price and amount math for concentrated liquidity, on Q64.96 square-root
  prices.

  A literal port of `SqrtPriceMath` (v3-core `contracts/libraries/SqrtPriceMath.sol`
  at `v1.0.0`, v4-core `src/libraries/SqrtPriceMath.sol` at `v4.0.0`). The two
  versions compute the same values and revert on the same inputs; v4-core only
  names its errors. Unchecked `uint256` products are wrapped as on chain, and
  `uint160(x)` truncations are kept.

  Reverts are returned as `{:error, reason}`:

    * `:invalid_price_or_liquidity` — a zero price or liquidity in
      `get_next_sqrt_price_from_input/4` or `get_next_sqrt_price_from_output/4`;
    * `:invalid_price` — a zero lower price in `get_amount_0_delta/4`;
    * `:price_overflow` — removing token0 would take the price past infinity;
    * `:not_enough_liquidity` — removing token1 would take the price to zero
      or below;
    * `:safe_cast_overflow` — a result does not fit in `uint160`;
    * `:arithmetic_overflow` — a checked `uint256` addition overflowed;
    * `:division_by_zero`, `:mul_div_overflow` — from `FullMath` or a checked
      division.

  The signed amount functions (`get_amount_0_delta/3`, `get_amount_1_delta/3`)
  use v3-core's sign: positive is owed to the pool, negative is owed by it.
  v4-core's versions return the negation (the caller's balance delta).
  """

  import Bitwise

  alias Uniswap.Math.FullMath

  @resolution 96
  @q96 1 <<< 96
  @uint128_max (1 <<< 128) - 1
  @uint160_max (1 <<< 160) - 1
  @uint256_max (1 <<< 256) - 1
  @int128_min -(1 <<< 127)
  @int128_max (1 <<< 127) - 1

  @typedoc "A Q64.96 square-root price (`uint160`)."
  @type sqrt_price :: non_neg_integer()

  @typedoc "The reasons the next-price functions revert."
  @type next_price_error ::
          :invalid_price_or_liquidity
          | :price_overflow
          | :not_enough_liquidity
          | :safe_cast_overflow
          | :arithmetic_overflow
          | FullMath.error()

  defguardp is_uint160(x) when is_integer(x) and x >= 0 and x <= @uint160_max
  defguardp is_uint128(x) when is_integer(x) and x >= 0 and x <= @uint128_max
  defguardp is_uint256(x) when is_integer(x) and x >= 0 and x <= @uint256_max
  defguardp is_int128(x) when is_integer(x) and x >= @int128_min and x <= @int128_max

  @doc """
  The next price after adding (`add = true`) or removing token0, rounding up
  (`getNextSqrtPriceFromAmount0RoundingUp`).
  """
  @spec get_next_sqrt_price_from_amount_0_rounding_up(
          sqrt_price(),
          non_neg_integer(),
          non_neg_integer(),
          boolean()
        ) :: {:ok, sqrt_price()} | {:error, next_price_error()}
  def get_next_sqrt_price_from_amount_0_rounding_up(sqrt_price, liquidity, amount, add)
      when is_uint160(sqrt_price) and is_uint128(liquidity) and is_uint256(amount) and
             is_boolean(add) do
    cond do
      amount == 0 -> {:ok, sqrt_price}
      add -> amount_0_add(sqrt_price, liquidity <<< @resolution, amount)
      true -> amount_0_remove(sqrt_price, liquidity <<< @resolution, amount)
    end
  end

  defp amount_0_add(sqrt_price, numerator_1, amount) do
    product = FullMath.mul_u256(amount, sqrt_price)
    denominator = FullMath.add_u256(numerator_1, product)

    if div(product, amount) == sqrt_price and denominator >= numerator_1 do
      with {:ok, result} <- FullMath.mul_div_rounding_up(numerator_1, sqrt_price, denominator) do
        {:ok, result &&& @uint160_max}
      end
    else
      # `numerator1 / sqrtPX96` is a checked division; the addition is checked.
      with {:ok, quotient} <- checked_div(numerator_1, sqrt_price),
           {:ok, divisor} <- checked_add(quotient, amount) do
        {:ok, FullMath.div_rounding_up(numerator_1, divisor) &&& @uint160_max}
      end
    end
  end

  defp amount_0_remove(sqrt_price, numerator_1, amount) do
    product = FullMath.mul_u256(amount, sqrt_price)

    if div(product, amount) == sqrt_price and numerator_1 > product do
      with {:ok, result} <-
             FullMath.mul_div_rounding_up(numerator_1, sqrt_price, numerator_1 - product) do
        to_uint160(result)
      end
    else
      {:error, :price_overflow}
    end
  end

  @doc """
  The next price after adding (`add = true`) or removing token1, rounding down
  (`getNextSqrtPriceFromAmount1RoundingDown`).
  """
  @spec get_next_sqrt_price_from_amount_1_rounding_down(
          sqrt_price(),
          non_neg_integer(),
          non_neg_integer(),
          boolean()
        ) :: {:ok, sqrt_price()} | {:error, next_price_error()}
  def get_next_sqrt_price_from_amount_1_rounding_down(sqrt_price, liquidity, amount, true)
      when is_uint160(sqrt_price) and is_uint128(liquidity) and is_uint256(amount) do
    quotient =
      if amount <= @uint160_max,
        do: checked_div(amount <<< @resolution, liquidity),
        else: FullMath.mul_div(amount, @q96, liquidity)

    with {:ok, quotient} <- quotient,
         {:ok, sum} <- checked_add(sqrt_price, quotient) do
      to_uint160(sum)
    end
  end

  def get_next_sqrt_price_from_amount_1_rounding_down(sqrt_price, liquidity, amount, false)
      when is_uint160(sqrt_price) and is_uint128(liquidity) and is_uint256(amount) do
    quotient =
      if amount <= @uint160_max,
        do: {:ok, FullMath.div_rounding_up(amount <<< @resolution, liquidity)},
        else: FullMath.mul_div_rounding_up(amount, @q96, liquidity)

    with {:ok, quotient} <- quotient do
      if sqrt_price > quotient,
        do: {:ok, sqrt_price - quotient},
        else: {:error, :not_enough_liquidity}
    end
  end

  @doc """
  The next price after swapping `amount_in` of the input token into the pool
  (`getNextSqrtPriceFromInput`). Rounds so the price does not pass the target.
  """
  @spec get_next_sqrt_price_from_input(
          sqrt_price(),
          non_neg_integer(),
          non_neg_integer(),
          boolean()
        ) ::
          {:ok, sqrt_price()} | {:error, next_price_error()}
  def get_next_sqrt_price_from_input(sqrt_price, liquidity, amount_in, zero_for_one)
      when is_uint160(sqrt_price) and is_uint128(liquidity) and is_uint256(amount_in) and
             is_boolean(zero_for_one) do
    cond do
      sqrt_price == 0 or liquidity == 0 ->
        {:error, :invalid_price_or_liquidity}

      zero_for_one ->
        get_next_sqrt_price_from_amount_0_rounding_up(sqrt_price, liquidity, amount_in, true)

      true ->
        get_next_sqrt_price_from_amount_1_rounding_down(sqrt_price, liquidity, amount_in, true)
    end
  end

  @doc """
  The next price after swapping `amount_out` of the output token out of the
  pool (`getNextSqrtPriceFromOutput`). Rounds so the price passes the target.
  """
  @spec get_next_sqrt_price_from_output(
          sqrt_price(),
          non_neg_integer(),
          non_neg_integer(),
          boolean()
        ) ::
          {:ok, sqrt_price()} | {:error, next_price_error()}
  def get_next_sqrt_price_from_output(sqrt_price, liquidity, amount_out, zero_for_one)
      when is_uint160(sqrt_price) and is_uint128(liquidity) and is_uint256(amount_out) and
             is_boolean(zero_for_one) do
    cond do
      sqrt_price == 0 or liquidity == 0 ->
        {:error, :invalid_price_or_liquidity}

      zero_for_one ->
        get_next_sqrt_price_from_amount_1_rounding_down(sqrt_price, liquidity, amount_out, false)

      true ->
        get_next_sqrt_price_from_amount_0_rounding_up(sqrt_price, liquidity, amount_out, false)
    end
  end

  @doc """
  The token0 amount between two prices for `liquidity`
  (`getAmount0Delta(uint160,uint160,uint128,bool)`), rounded up or down.

  The prices may come in either order. A zero lower price reverts with
  `:invalid_price`.
  """
  @spec get_amount_0_delta(sqrt_price(), sqrt_price(), non_neg_integer(), boolean()) ::
          {:ok, non_neg_integer()} | {:error, :invalid_price}
  def get_amount_0_delta(sqrt_price_a, sqrt_price_b, liquidity, round_up)
      when is_uint160(sqrt_price_a) and is_uint160(sqrt_price_b) and is_uint128(liquidity) and
             is_boolean(round_up) do
    {lower, upper} = sort(sqrt_price_a, sqrt_price_b)

    if lower == 0 do
      {:error, :invalid_price}
    else
      # `upper >= lower > 0` and the quotient is at most `liquidity << 96`, so
      # neither FullMath call can revert here.
      product = (liquidity <<< @resolution) * (upper - lower)

      if round_up do
        {:ok, FullMath.div_rounding_up(ceil_div(product, upper), lower)}
      else
        {:ok, div(div(product, upper), lower)}
      end
    end
  end

  @doc """
  The token1 amount between two prices for `liquidity`
  (`getAmount1Delta(uint160,uint160,uint128,bool)`), rounded up or down.

  The prices may come in either order. Never reverts: the result is below
  `2^192`.
  """
  @spec get_amount_1_delta(sqrt_price(), sqrt_price(), non_neg_integer(), boolean()) ::
          non_neg_integer()
  def get_amount_1_delta(sqrt_price_a, sqrt_price_b, liquidity, round_up)
      when is_uint160(sqrt_price_a) and is_uint160(sqrt_price_b) and is_uint128(liquidity) and
             is_boolean(round_up) do
    product = liquidity * abs(sqrt_price_b - sqrt_price_a)
    if round_up, do: ceil_div(product, @q96), else: div(product, @q96)
  end

  @doc """
  The signed token0 amount for a liquidity change
  (`getAmount0Delta(uint160,uint160,int128)`): rounded up and positive when
  liquidity is added, rounded down and negative when it is removed.
  """
  @spec get_amount_0_delta(sqrt_price(), sqrt_price(), integer()) ::
          {:ok, integer()} | {:error, :invalid_price}
  def get_amount_0_delta(sqrt_price_a, sqrt_price_b, liquidity_delta)
      when is_int128(liquidity_delta) do
    if liquidity_delta < 0 do
      with {:ok, amount} <-
             get_amount_0_delta(sqrt_price_a, sqrt_price_b, -liquidity_delta, false) do
        {:ok, -amount}
      end
    else
      get_amount_0_delta(sqrt_price_a, sqrt_price_b, liquidity_delta, true)
    end
  end

  @doc """
  The signed token1 amount for a liquidity change
  (`getAmount1Delta(uint160,uint160,int128)`): rounded up and positive when
  liquidity is added, rounded down and negative when it is removed.
  """
  @spec get_amount_1_delta(sqrt_price(), sqrt_price(), integer()) :: integer()
  def get_amount_1_delta(sqrt_price_a, sqrt_price_b, liquidity_delta)
      when is_int128(liquidity_delta) do
    if liquidity_delta < 0,
      do: -get_amount_1_delta(sqrt_price_a, sqrt_price_b, -liquidity_delta, false),
      else: get_amount_1_delta(sqrt_price_a, sqrt_price_b, liquidity_delta, true)
  end

  defp sort(a, b) when a > b, do: {b, a}
  defp sort(a, b), do: {a, b}

  defp ceil_div(x, y) do
    if rem(x, y) > 0, do: div(x, y) + 1, else: div(x, y)
  end

  defp checked_div(_x, 0), do: {:error, :division_by_zero}
  defp checked_div(x, y), do: {:ok, div(x, y)}

  defp checked_add(x, y) when x + y > @uint256_max, do: {:error, :arithmetic_overflow}
  defp checked_add(x, y), do: {:ok, x + y}

  defp to_uint160(x) when x > @uint160_max, do: {:error, :safe_cast_overflow}
  defp to_uint160(x), do: {:ok, x}
end
