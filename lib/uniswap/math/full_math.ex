defmodule Uniswap.Math.FullMath do
  @moduledoc """
  512-bit multiply-then-divide and wrapping `uint256` arithmetic.

  A port of `FullMath` (v3-core `contracts/libraries/FullMath.sol` at `v1.0.0`,
  v4-core `src/libraries/FullMath.sol` at `v4.0.0`; the two agree on every
  input) and `UnsafeMath`. Elixir integers have arbitrary precision, so the
  512-bit intermediate product is exact and the port only has to reproduce the
  reverts: a zero denominator and a result that does not fit in 256 bits.

  A Solidity revert is returned as `{:error, reason}`:

    * `:division_by_zero` — the denominator is zero;
    * `:mul_div_overflow` — the result is at least `2^256`.

  The wrapping helpers model `unchecked` `uint256` arithmetic, which Uniswap
  uses for fee-growth accumulators and their differences.
  """

  import Bitwise

  @uint256_max (1 <<< 256) - 1

  @typedoc "An unsigned 256-bit integer."
  @type uint256 :: non_neg_integer()

  @typedoc "The reasons `mul_div/3` and `mul_div_rounding_up/3` revert."
  @type error :: :division_by_zero | :mul_div_overflow

  defguardp is_uint256(x) when is_integer(x) and x >= 0 and x <= @uint256_max

  @doc """
  The largest `uint256`, `2^256 - 1`.
  """
  @spec uint256_max() ::
          115_792_089_237_316_195_423_570_985_008_687_907_853_269_984_665_640_564_039_457_584_007_913_129_639_935
  def uint256_max, do: @uint256_max

  @doc """
  `floor(a * b / denominator)` with a full-precision intermediate product
  (`FullMath.mulDiv`).

  ## Examples

      iex> Uniswap.Math.FullMath.mul_div(7, 3, 2)
      {:ok, 10}

      iex> Uniswap.Math.FullMath.mul_div(1, 1, 0)
      {:error, :division_by_zero}
  """
  @spec mul_div(uint256(), uint256(), uint256()) :: {:ok, uint256()} | {:error, error()}
  def mul_div(a, b, denominator)
      when is_uint256(a) and is_uint256(b) and is_uint256(denominator) do
    if denominator == 0 do
      {:error, :division_by_zero}
    else
      check_result(div(a * b, denominator))
    end
  end

  @doc """
  `ceil(a * b / denominator)` with a full-precision intermediate product
  (`FullMath.mulDivRoundingUp`).

  ## Examples

      iex> Uniswap.Math.FullMath.mul_div_rounding_up(7, 3, 2)
      {:ok, 11}

      iex> Uniswap.Math.FullMath.mul_div_rounding_up(Uniswap.Math.FullMath.uint256_max(), 1, 1)
      {:ok, Uniswap.Math.FullMath.uint256_max()}
  """
  @spec mul_div_rounding_up(uint256(), uint256(), uint256()) ::
          {:ok, uint256()} | {:error, error()}
  def mul_div_rounding_up(a, b, denominator)
      when is_uint256(a) and is_uint256(b) and is_uint256(denominator) do
    if denominator == 0 do
      {:error, :division_by_zero}
    else
      product = a * b
      quotient = div(product, denominator)

      if rem(product, denominator) > 0,
        do: check_result(quotient + 1),
        else: check_result(quotient)
    end
  end

  @doc """
  `UnsafeMath.divRoundingUp`: `ceil(x / y)` with EVM division semantics, so a
  zero divisor gives `0` instead of reverting.
  """
  @spec div_rounding_up(uint256(), uint256()) :: uint256()
  def div_rounding_up(_x, 0), do: 0

  def div_rounding_up(x, y) when is_uint256(x) and is_uint256(y) do
    if rem(x, y) > 0, do: div(x, y) + 1, else: div(x, y)
  end

  @doc """
  Wrapping `uint256` addition (`unchecked { a + b }`).
  """
  @spec add_u256(uint256(), uint256()) :: uint256()
  def add_u256(a, b) when is_integer(a) and is_integer(b), do: a + b &&& @uint256_max

  @doc """
  Wrapping `uint256` subtraction (`unchecked { a - b }`).

  ## Examples

      iex> Uniswap.Math.FullMath.sub_u256(0, 1) == Uniswap.Math.FullMath.uint256_max()
      true
  """
  @spec sub_u256(uint256(), uint256()) :: uint256()
  def sub_u256(a, b) when is_integer(a) and is_integer(b), do: a - b &&& @uint256_max

  @doc """
  Wrapping `uint256` multiplication (`unchecked { a * b }`).
  """
  @spec mul_u256(uint256(), uint256()) :: uint256()
  def mul_u256(a, b) when is_integer(a) and is_integer(b), do: a * b &&& @uint256_max

  defp check_result(result) when result > @uint256_max, do: {:error, :mul_div_overflow}
  defp check_result(result), do: {:ok, result}
end
