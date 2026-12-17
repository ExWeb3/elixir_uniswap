defmodule Uniswap.Tick.Bitmap do
  @moduledoc """
  The packed map of initialized ticks: `TickBitmap` (v3-core
  `contracts/libraries/TickBitmap.sol` at `v1.0.0`, v4-core
  `src/libraries/TickBitmap.sol` at `v4.0.0`; both compute the same values).

  The bitmap maps a word position (`int16`) to a 256-bit word. Bit `b` of word
  `w` is set when the compressed tick `w * 256 + b` (a tick divided by the tick
  spacing, rounded towards negative infinity) is initialized. A word that
  becomes zero is removed from the map, so two bitmaps with the same
  initialized ticks are equal.

  `next_initialized_tick_within_one_word/4` is a literal port: it never looks
  past the current word, so a swap stops at every 256-tick word boundary even
  when no tick there is initialized.
  """

  import Bitwise

  @word_bits 256
  @bit_pos_mask 0xFF
  @word_shift 8
  @max_bit_pos 255
  @min_tick_spacing 1
  @max_tick_spacing 32_767

  @typedoc "Word position (`int16`) to 256-bit word."
  @type t :: %{optional(integer()) => pos_integer()}

  @typedoc "A tick spacing: `1..32_767`, V4's bounds (V3 allows up to 16,383)."
  @type tick_spacing :: 1..32_767

  defguardp is_tick_spacing(s)
            when is_integer(s) and s >= @min_tick_spacing and s <= @max_tick_spacing

  @doc """
  The tick divided by the tick spacing, rounded towards negative infinity
  (`TickBitmap.compress`).

  ## Examples

      iex> Uniswap.Tick.Bitmap.compress(-1, 10)
      -1

      iex> Uniswap.Tick.Bitmap.compress(19, 10)
      1
  """
  @spec compress(integer(), tick_spacing()) :: integer()
  def compress(tick, tick_spacing) when is_integer(tick) and is_tick_spacing(tick_spacing) do
    compressed = div(tick, tick_spacing)
    if rem(tick, tick_spacing) < 0, do: compressed - 1, else: compressed
  end

  @doc """
  The word position and bit position of a compressed tick
  (`TickBitmap.position`).

  ## Examples

      iex> Uniswap.Tick.Bitmap.position(-1)
      {-1, 255}

      iex> Uniswap.Tick.Bitmap.position(256)
      {1, 0}
  """
  @spec position(integer()) :: {integer(), 0..255}
  def position(compressed) when is_integer(compressed) do
    {compressed >>> @word_shift, compressed &&& @bit_pos_mask}
  end

  @doc """
  Flips the initialized state of `tick` (`TickBitmap.flipTick`).

  Reverts with `:tick_misaligned` when `tick` is not a multiple of
  `tick_spacing`.
  """
  @spec flip_tick(t(), integer(), tick_spacing()) :: {:ok, t()} | {:error, :tick_misaligned}
  def flip_tick(bitmap, tick, tick_spacing)
      when is_map(bitmap) and is_integer(tick) and is_tick_spacing(tick_spacing) do
    if rem(tick, tick_spacing) != 0 do
      {:error, :tick_misaligned}
    else
      {word_pos, bit_pos} = position(div(tick, tick_spacing))

      case bxor(Map.get(bitmap, word_pos, 0), 1 <<< bit_pos) do
        0 -> {:ok, Map.delete(bitmap, word_pos)}
        word -> {:ok, Map.put(bitmap, word_pos, word)}
      end
    end
  end

  @doc """
  Whether `tick` is initialized in the bitmap. `tick` must be a multiple of
  `tick_spacing`.
  """
  @spec initialized?(t(), integer(), tick_spacing()) :: boolean()
  def initialized?(bitmap, tick, tick_spacing)
      when is_map(bitmap) and is_integer(tick) and is_tick_spacing(tick_spacing) do
    {word_pos, bit_pos} = position(compress(tick, tick_spacing))
    (Map.get(bitmap, word_pos, 0) >>> bit_pos &&& 1) == 1
  end

  @doc """
  The next initialized tick in the same 256-tick word as `tick`, searching
  down (`lte = true`, at or below `tick`) or up (strictly above `tick`)
  (`TickBitmap.nextInitializedTickWithinOneWord`).

  Returns `{next, initialized?}`. When no tick in the word is initialized,
  `next` is the word's last tick in the search direction and `initialized?` is
  false.
  """
  @spec next_initialized_tick_within_one_word(t(), integer(), tick_spacing(), boolean()) ::
          {integer(), boolean()}
  def next_initialized_tick_within_one_word(bitmap, tick, tick_spacing, true)
      when is_map(bitmap) and is_integer(tick) and is_tick_spacing(tick_spacing) do
    compressed = compress(tick, tick_spacing)
    {word_pos, bit_pos} = position(compressed)
    # All the 1s at or to the right of the current bit position.
    mask = (1 <<< (bit_pos + 1)) - 1
    masked = Map.get(bitmap, word_pos, 0) &&& mask

    if masked != 0 do
      {(compressed - (bit_pos - most_significant_bit(masked))) * tick_spacing, true}
    else
      {(compressed - bit_pos) * tick_spacing, false}
    end
  end

  def next_initialized_tick_within_one_word(bitmap, tick, tick_spacing, false)
      when is_map(bitmap) and is_integer(tick) and is_tick_spacing(tick_spacing) do
    # Start from the word of the next tick: the current tick's state does not
    # matter.
    compressed = compress(tick, tick_spacing) + 1
    {word_pos, bit_pos} = position(compressed)
    # All the 1s at or to the left of the bit position, within the word.
    mask = (1 <<< @word_bits) - (1 <<< bit_pos)
    masked = Map.get(bitmap, word_pos, 0) &&& mask

    if masked != 0 do
      {(compressed + (least_significant_bit(masked) - bit_pos)) * tick_spacing, true}
    else
      {(compressed + (@max_bit_pos - bit_pos)) * tick_spacing, false}
    end
  end

  # BitMath.mostSignificantBit for a non-zero word: a binary search over the
  # bit index, as the Solidity does.
  defp most_significant_bit(x), do: msb(x, 128, 0)

  defp msb(_x, 0, acc), do: acc

  defp msb(x, half, acc) do
    if x >>> half != 0, do: msb(x >>> half, half >>> 1, acc + half), else: msb(x, half >>> 1, acc)
  end

  # BitMath.leastSignificantBit for a non-zero word: isolate the lowest set bit.
  defp least_significant_bit(x), do: most_significant_bit(x &&& -x)
end
