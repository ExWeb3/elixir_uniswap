defmodule Uniswap.Math.LiquidityMath do
  @moduledoc """
  `LiquidityMath.addDelta`: adds a signed `int128` delta to an unsigned
  `uint128` liquidity.

  v3-core (`v1.0.0`) reverts with `LS` when the result is negative and `LA`
  when it does not fit in 128 bits; v4-core (`v4.0.0`) reverts with
  `SafeCastOverflow` in both cases. Both versions revert on exactly the same
  inputs, reported here as `:liquidity_underflow` and `:liquidity_overflow`.
  """

  import Bitwise

  @uint128_max (1 <<< 128) - 1
  @int128_min -(1 <<< 127)
  @int128_max (1 <<< 127) - 1

  @doc """
  Adds `delta` to `liquidity`.

  ## Examples

      iex> Uniswap.Math.LiquidityMath.add_delta(1, -1)
      {:ok, 0}

      iex> Uniswap.Math.LiquidityMath.add_delta(0, -1)
      {:error, :liquidity_underflow}

      iex> Uniswap.Math.LiquidityMath.add_delta(Bitwise.bsl(1, 128) - 1, 1)
      {:error, :liquidity_overflow}
  """
  @spec add_delta(non_neg_integer(), integer()) ::
          {:ok, non_neg_integer()} | {:error, :liquidity_underflow | :liquidity_overflow}
  def add_delta(liquidity, delta)
      when is_integer(liquidity) and liquidity >= 0 and liquidity <= @uint128_max and
             is_integer(delta) and delta >= @int128_min and delta <= @int128_max do
    case liquidity + delta do
      result when result < 0 -> {:error, :liquidity_underflow}
      result when result > @uint128_max -> {:error, :liquidity_overflow}
      result -> {:ok, result}
    end
  end
end
