defmodule Uniswap.V4.ProtocolFee do
  @moduledoc """
  The Uniswap V4 protocol fee: `ProtocolFeeLibrary` (v4-core
  `src/libraries/ProtocolFeeLibrary.sol` at `v4.0.0`) and the per-step split
  of `Pool.swap`.

  A pool's protocol fee is a `uint24` holding two 12-bit values in pips: the
  low 12 bits apply to zero-for-one swaps (token0 in), the high 12 bits to
  one-for-zero swaps. Each is at most 1,000 pips (0.1%). The protocol fee is
  taken from the input first and the LP fee from what remains, so the total
  swap fee is `protocol_fee + lp_fee - protocol_fee * lp_fee / 1_000_000`
  (`calculate_swap_fee/2`).
  """

  import Bitwise

  alias Uniswap.Math.FullMath

  @max_protocol_fee 1_000
  @pips_denominator 1_000_000
  @fee_mask 0xFFF
  @one_for_zero_shift 12

  @typedoc "A directional protocol fee in pips: 12 bits, at most 1,000 when valid."
  @type fee :: 0..0xFFF

  @doc """
  The largest directional protocol fee, 1,000 pips.
  """
  @spec max_protocol_fee() :: 1_000
  def max_protocol_fee, do: @max_protocol_fee

  @doc """
  The denominator of a fee in pips, 1,000,000.
  """
  @spec pips_denominator() :: 1_000_000
  def pips_denominator, do: @pips_denominator

  @doc """
  The zero-for-one protocol fee of a packed `uint24` (`getZeroForOneFee`).
  """
  @spec zero_for_one_fee(non_neg_integer()) :: fee()
  def zero_for_one_fee(packed) when is_integer(packed) and packed >= 0, do: packed &&& @fee_mask

  @doc """
  The one-for-zero protocol fee of a packed `uint24` (`getOneForZeroFee`).
  """
  @spec one_for_zero_fee(non_neg_integer()) :: fee()
  def one_for_zero_fee(packed) when is_integer(packed) and packed >= 0,
    do: packed >>> @one_for_zero_shift &&& @fee_mask

  @doc """
  Splits a packed `uint24` protocol fee into `{zero_for_one, one_for_zero}`.

  ## Examples

      iex> Uniswap.V4.ProtocolFee.unpack(0x3E8_1F4)
      {500, 1000}
  """
  @spec unpack(non_neg_integer()) :: {fee(), fee()}
  def unpack(packed), do: {zero_for_one_fee(packed), one_for_zero_fee(packed)}

  @doc """
  Packs `{zero_for_one, one_for_zero}` into the `uint24` the contract stores.

  ## Examples

      iex> Uniswap.V4.ProtocolFee.pack({500, 1000})
      0x3E8_1F4
  """
  @spec pack({fee(), fee()}) :: non_neg_integer()
  def pack({zero_for_one, one_for_zero})
      when zero_for_one in 0..@fee_mask and one_for_zero in 0..@fee_mask,
      do: one_for_zero <<< @one_for_zero_shift ||| zero_for_one

  @doc """
  Whether both directional fees of a packed `uint24` are at most 1,000 pips
  (`isValidProtocolFee`).
  """
  @spec valid?(non_neg_integer()) :: boolean()
  def valid?(packed) when is_integer(packed) and packed >= 0 do
    zero_for_one_fee(packed) <= @max_protocol_fee and
      (packed &&& @fee_mask <<< @one_for_zero_shift) <
        (@max_protocol_fee + 1) <<< @one_for_zero_shift
  end

  @doc """
  The total swap fee in pips for a directional protocol fee and an LP fee
  (`calculateSwapFee`): `protocol_fee + lp_fee - protocol_fee * lp_fee / 1e6`,
  rounded so the total is never below the parts.

  `Pool.swap` uses the LP fee alone when the protocol fee is zero; with a zero
  protocol fee this function returns the LP fee too.

  ## Examples

      iex> Uniswap.V4.ProtocolFee.calculate_swap_fee(1_000, 3_000)
      3_997

      iex> Uniswap.V4.ProtocolFee.calculate_swap_fee(1_000, 1_000_000)
      1_000_000
  """
  @spec calculate_swap_fee(fee(), non_neg_integer()) :: non_neg_integer()
  def calculate_swap_fee(protocol_fee, lp_fee)
      when is_integer(protocol_fee) and protocol_fee >= 0 and is_integer(lp_fee) and lp_fee >= 0 do
    protocol_fee = protocol_fee &&& @fee_mask
    lp_fee = lp_fee &&& 0xFFFFFF
    protocol_fee + lp_fee - div(protocol_fee * lp_fee, @pips_denominator)
  end

  @doc """
  The protocol's cut of one swap step's fee (`Pool.swap`, v4-core
  `src/libraries/Pool.sol` at `v4.0.0`, lines 385-398).

  `amount_in` excludes the fee. When the swap fee equals the protocol fee the
  LP fee is zero and the whole step fee goes to the protocol; otherwise the cut
  is `(amount_in + fee_amount) * protocol_fee / 1e6`, rounded down in favour
  of LPs. A zero protocol fee takes nothing.

  Returns `{lp_fee_amount, protocol_fee_amount}`, using the contract's
  unchecked arithmetic.

  ## Examples

      iex> Uniswap.V4.ProtocolFee.split_step_fee(997_000, 3_000, 1_000, 3_997)
      {2_000, 1_000}
  """
  @spec split_step_fee(non_neg_integer(), non_neg_integer(), fee(), non_neg_integer()) ::
          {non_neg_integer(), non_neg_integer()}
  def split_step_fee(_amount_in, fee_amount, 0, _swap_fee), do: {fee_amount, 0}

  def split_step_fee(amount_in, fee_amount, protocol_fee, swap_fee) do
    delta =
      if swap_fee == protocol_fee do
        fee_amount
      else
        amount_in
        |> FullMath.add_u256(fee_amount)
        |> FullMath.mul_u256(protocol_fee)
        |> div(@pips_denominator)
      end

    {FullMath.sub_u256(fee_amount, delta), delta}
  end
end
