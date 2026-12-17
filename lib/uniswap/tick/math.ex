defmodule Uniswap.Tick.Math do
  @moduledoc """
  Math library for computing sqrt prices from ticks and vice versa
  """

  import Bitwise

  @min_tick -887_272
  @max_tick -@min_tick
  @min_sqrt_ratio 4_295_128_739
  @max_sqrt_ratio 1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_342

  @uint256_max Ethers.Types.max({:uint, 256})

  @tick_base 1.0001

  # Constants of `TickMath.getTickAtSqrtRatio` (Uniswap v3-core
  # contracts/libraries/TickMath.sol, `getTickAtSqrtPrice` in v4-core).

  # `sqrtPriceX96 << 32` turns the Q64.96 sqrt price into a Q128.128 ratio.
  @q96_to_q128_shift 32
  # Fractional bits of the Q128.128 ratio and of the Q22.128 log_sqrt10001.
  @q128_fraction_bits 128
  # `r` is the ratio normalized to a Q1.127 number in [1, 2).
  @q127_fraction_bits 127
  # Bit index of 2.0 in a Q1.127 number: set when the squared `r` is >= 2.
  @q127_two_bit 128
  # `log_2` is a signed Q64.64 number.
  @log_2_fraction_bits 64
  # The 14 squaring iterations set the fraction bits 63 down to 50.
  @log_2_fraction_bit_range 63..50//-1
  # Multiplier from log_2 (Q64.64) to log_sqrt(1.0001) (Q22.128).
  @log_sqrt10001_factor 255_738_958_999_603_826_347_141
  # Ceiling of the maximum error when approximating log_sqrt10001(x).
  @tick_low_error_bound 3_402_992_956_809_132_418_596_140_100_660_247_210
  # Minimum error when approximating log_sqrt10001(x) for sqrt prices in
  # (2^-64, 2^64). MIN_SQRT_RATIO is above 2^-64.
  @tick_hi_error_bound 291_339_464_771_989_622_907_027_621_153_398_088_495

  # The most significant bit binary search: `f := shl(power, gt(r, threshold))`.
  @msb_steps [
    {7, 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF},
    {6, 0xFFFFFFFFFFFFFFFF},
    {5, 0xFFFFFFFF},
    {4, 0xFFFF},
    {3, 0xFF},
    {2, 0xF},
    {1, 0x3},
    {0, 0x1}
  ]

  # Solidity's int24(int256) conversion keeps the low 24 bits, two's complement.
  @int24_mask 0xFFFFFF
  @int24_sign_bit 0x800000
  @int24_modulus 0x1000000

  @doc """
  Calculates sqrt(1.0001^tick) * 2^96
  """
  def sqrt_ratio_at_tick(tick) do
    abs_tick = abs(tick)

    if abs_tick <= @max_tick do
      ratio =
        if (abs_tick &&& 0x1) != 0,
          do: 0xFFFCB933BD6FAD37AA2D162D1A594001,
          else: 0x100000000000000000000000000000000

      ratio =
        ratio
        |> tick_step(abs_tick, 0x2, 0xFFF97272373D413259A46990580E213A)
        |> tick_step(abs_tick, 0x4, 0xFFF2E50F5F656932EF12357CF3C7FDCC)
        |> tick_step(abs_tick, 0x8, 0xFFE5CACA7E10E4E61C3624EAA0941CD0)
        |> tick_step(abs_tick, 0x10, 0xFFCB9843D60F6159C9DB58835C926644)
        |> tick_step(abs_tick, 0x20, 0xFF973B41FA98C081472E6896DFB254C0)
        |> tick_step(abs_tick, 0x40, 0xFF2EA16466C96A3843EC78B326B52861)
        |> tick_step(abs_tick, 0x80, 0xFE5DEE046A99A2A811C461F1969C3053)
        |> tick_step(abs_tick, 0x100, 0xFCBE86C7900A88AEDCFFC83B479AA3A4)
        |> tick_step(abs_tick, 0x200, 0xF987A7253AC413176F2B074CF7815E54)
        |> tick_step(abs_tick, 0x400, 0xF3392B0822B70005940C7A398E4B70F3)
        |> tick_step(abs_tick, 0x800, 0xE7159475A2C29B7443B29C7FA6E889D9)
        |> tick_step(abs_tick, 0x1000, 0xD097F3BDFD2022B8845AD8F792AA5825)
        |> tick_step(abs_tick, 0x2000, 0xA9F746462D870FDF8A65DC1F90E061E5)
        |> tick_step(abs_tick, 0x4000, 0x70D869A156D2A1B890BB3DF62BAF32F7)
        |> tick_step(abs_tick, 0x8000, 0x31BE135F97D08FD981231505542FCFA6)
        |> tick_step(abs_tick, 0x10000, 0x9AA508B5B7A84E1C677DE54F3E99BC9)
        |> tick_step(abs_tick, 0x20000, 0x5D6AF8DEDB81196699C329225EE604)
        |> tick_step(abs_tick, 0x40000, 0x2216E584F5FA1EA926041BEDFE98)
        |> tick_step(abs_tick, 0x80000, 0x48A170391F7DC42444E8FA2)

      ratio =
        if tick > 0 do
          div(@uint256_max, ratio)
        else
          ratio
        end

      sqrt_price_x96 = (ratio >>> 32) + if(rem(ratio, 1 <<< 32) == 0, do: 0, else: 1)
      {:ok, sqrt_price_x96}
    else
      {:error, :invalid_tick}
    end
  end

  @doc "Same as `sqrt_ratio_at_tick/1` but raises on errors"
  def sqrt_ratio_at_tick!(tick) do
    case sqrt_ratio_at_tick(tick) do
      {:ok, sqrt_price_x96} -> sqrt_price_x96
      {:error, :invalid_tick} -> raise ArgumentError, "Invalid Tick"
    end
  end

  @doc """
  Calculates the greatest tick such that `sqrt_ratio_at_tick(tick) <= sqrt_ratio`.

  This is the reverse of `sqrt_ratio_at_tick/1`: an exact integer port of
  `TickMath.getTickAtSqrtRatio` (v3-core; `getTickAtSqrtPrice` in v4-core), so
  it floors like the protocol does, also for negative ticks.

  `sqrt_ratio` is a Q64.96 sqrt price. It must be an integer with
  `#{@min_sqrt_ratio} <= sqrt_ratio < #{@max_sqrt_ratio}`; the upper bound is
  exclusive because a pool price can never reach the price at the max tick.
  Other input returns `{:error, :invalid_sqrt_ratio}`.

  ## Examples

      iex> Uniswap.Tick.Math.tick_at_sqrt_ratio(79_228_162_514_264_337_593_543_950_336)
      {:ok, 0}

      iex> Uniswap.Tick.Math.tick_at_sqrt_ratio(79_228_162_514_264_337_593_543)
      {:ok, -276_325}
  """
  @spec tick_at_sqrt_ratio(non_neg_integer()) :: {:ok, integer()} | {:error, :invalid_sqrt_ratio}
  def tick_at_sqrt_ratio(sqrt_ratio)
      when is_integer(sqrt_ratio) and sqrt_ratio >= @min_sqrt_ratio and
             sqrt_ratio < @max_sqrt_ratio do
    ratio = sqrt_ratio <<< @q96_to_q128_shift
    msb = most_significant_bit(ratio)

    # Solidity: `if (msb >= 128) r = ratio >> (msb - 127); else r = ratio << (127 - msb);`
    r =
      if msb > @q127_fraction_bits,
        do: ratio >>> (msb - @q127_fraction_bits),
        else: ratio <<< (@q127_fraction_bits - msb)

    # int256 in Solidity: negative for prices below 1. Elixir's `|||`, `>>>`
    # and `&&&` treat negative integers as two's complement, and `>>>` is an
    # arithmetic shift that floors, like Solidity's signed `>>` (`sar`).
    log_2 = (msb - @q128_fraction_bits) <<< @log_2_fraction_bits
    {log_2, _r} = Enum.reduce(@log_2_fraction_bit_range, {log_2, r}, &log_2_step/2)

    log_sqrt10001 = log_2 * @log_sqrt10001_factor

    tick_low = int24((log_sqrt10001 - @tick_low_error_bound) >>> @q128_fraction_bits)
    tick_hi = int24((log_sqrt10001 + @tick_hi_error_bound) >>> @q128_fraction_bits)

    # `tick_hi` never exceeds the max tick here; if it did, the raise mirrors
    # Solidity's `getSqrtRatioAtTick` revert.
    cond do
      tick_low == tick_hi -> {:ok, tick_low}
      sqrt_ratio_at_tick!(tick_hi) <= sqrt_ratio -> {:ok, tick_hi}
      true -> {:ok, tick_low}
    end
  end

  def tick_at_sqrt_ratio(_sqrt_ratio), do: {:error, :invalid_sqrt_ratio}

  @doc "Same as `tick_at_sqrt_ratio/1` but raises on errors"
  @spec tick_at_sqrt_ratio!(non_neg_integer()) :: integer()
  def tick_at_sqrt_ratio!(sqrt_ratio) do
    case tick_at_sqrt_ratio(sqrt_ratio) do
      {:ok, tick} -> tick
      {:error, :invalid_sqrt_ratio} -> raise ArgumentError, "Invalid Ratio"
    end
  end

  @doc """
  Returns the nearest smaller valid tick with respect to the tick spacing

  ## Examples

      iex> Uniswap.Tick.Math.prev_valid_tick(53, 10)
      50

      iex> Uniswap.Tick.Math.prev_valid_tick(59, 10)
      50

      iex> Uniswap.Tick.Math.prev_valid_tick(90, 10)
      90

      iex> Uniswap.Tick.Math.prev_valid_tick(-90, 10)
      -90

      iex> Uniswap.Tick.Math.prev_valid_tick(0, 10)
      0

      iex> Uniswap.Tick.Math.prev_valid_tick(-54, 10)
      -60

      iex> Uniswap.Tick.Math.prev_valid_tick(22, 8)
      16

      iex> Uniswap.Tick.Math.prev_valid_tick(-887_272, 10)
      -887_270

      iex> Uniswap.Tick.Math.prev_valid_tick(-887_270, 10)
      -887_270
  """
  def prev_valid_tick(tick, tick_spacing) do
    r = rem(tick, tick_spacing)

    new_tick =
      cond do
        r > 0 -> tick - r
        r < 0 -> tick - (tick_spacing + r)
        true -> tick
      end

    if new_tick < @min_tick do
      next_valid_tick(tick, tick_spacing)
    else
      new_tick
    end
  end

  @doc """
  Return the nearest bigger valid tick with respect to the tick spacing

  ## Examples

      iex> Uniswap.Tick.Math.next_valid_tick(53, 10)
      60

      iex> Uniswap.Tick.Math.next_valid_tick(59, 10)
      60

      iex> Uniswap.Tick.Math.next_valid_tick(90, 10)
      90

      iex> Uniswap.Tick.Math.next_valid_tick(-90, 10)
      -90

      iex> Uniswap.Tick.Math.next_valid_tick(0, 10)
      0

      iex> Uniswap.Tick.Math.next_valid_tick(-54, 10)
      -50

      iex> Uniswap.Tick.Math.next_valid_tick(22, 8)
      24

      iex> Uniswap.Tick.Math.next_valid_tick(887_272, 10)
      887_270
  """
  def next_valid_tick(tick, tick_spacing) do
    r = rem(tick, tick_spacing)

    new_tick =
      cond do
        r > 0 -> tick + (tick_spacing - r)
        r < 0 -> tick - r
        true -> tick
      end

    if new_tick > @max_tick do
      prev_valid_tick(tick, tick_spacing)
    else
      new_tick
    end
  end

  @doc """
  Base for tick calculatio: 1.0001
  """
  def tick_base, do: @tick_base

  defp tick_step(ratio, abs_tick, comp, mul) do
    if (abs_tick &&& comp) != 0 do
      (ratio * mul) >>> 128
    else
      ratio
    end
  end

  # BitMath.mostSignificantBit as v3-core's getTickAtSqrtRatio inlines it:
  # `f := shl(power, gt(r, threshold)); msb := or(msb, f); r := shr(f, r)`.
  defp most_significant_bit(x) do
    {msb, _r} =
      Enum.reduce(@msb_steps, {0, x}, fn {power, threshold}, {msb, r} ->
        f = if r > threshold, do: 1 <<< power, else: 0
        {msb ||| f, r >>> f}
      end)

    msb
  end

  # One squaring iteration: `r := shr(127, mul(r, r)); f := shr(128, r);
  # log_2 := or(log_2, shl(bit, f)); r := shr(f, r)`. `r` stays below 2^128, so
  # `r * r` fits in the 256-bit word as it does on chain.
  defp log_2_step(bit, {log_2, r}) do
    r = (r * r) >>> @q127_fraction_bits
    f = r >>> @q127_two_bit
    {log_2 ||| f <<< bit, r >>> f}
  end

  defp int24(value) do
    low = value &&& @int24_mask
    if low >= @int24_sign_bit, do: low - @int24_modulus, else: low
  end
end
