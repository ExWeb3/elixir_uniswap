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
  # `LPFeeLibrary.MAX_LP_FEE`: 100% in pips.
  @max_lp_fee 1_000_000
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
  The smallest LP fee in pips, `0..1_000_000`, whose total swap fee under
  `protocol_fee` is `swap_fee`: `calculate_swap_fee/2` inverted, for example
  to recover a swap's LP fee from the swap fee its `Swap` event emitted.

  `protocol_fee` is the fee of the swap's direction, taken as
  `calculate_swap_fee/2` takes it: `zero_for_one_fee/1` or
  `one_for_zero_fee/1` of the packed value.

  The swap fee rises by 0 or 1 pip with each pip of LP fee (a 12-bit protocol
  fee's share of one more pip is below one pip), from `protocol_fee` at an LP
  fee of zero to 1,000,000 at an LP fee of 1,000,000. So every swap fee in
  `protocol_fee..1_000_000` has an exact inverse, and any other swap fee
  returns `{:error, :no_lp_fee}`, as do arguments that are not non-negative
  integers. When several LP fees give the same swap fee, the smallest is
  returned: under a 1,000-pip protocol fee both 2,999 and 3,000 give 3,997.
  With a zero protocol fee the LP fee is the swap fee.

  ## Examples

      iex> Uniswap.V4.ProtocolFee.lp_fee_for_swap_fee(1_000, 3_997)
      {:ok, 2_999}

      iex> Uniswap.V4.ProtocolFee.lp_fee_for_swap_fee(0, 3_000)
      {:ok, 3_000}

      iex> Uniswap.V4.ProtocolFee.lp_fee_for_swap_fee(1_000, 999)
      {:error, :no_lp_fee}
  """
  @spec lp_fee_for_swap_fee(fee(), non_neg_integer()) ::
          {:ok, 0..1_000_000} | {:error, :no_lp_fee}
  def lp_fee_for_swap_fee(protocol_fee, swap_fee)
      when is_integer(protocol_fee) and protocol_fee >= 0 and is_integer(swap_fee) do
    lp_fee = smallest_lp_fee_reaching(protocol_fee, swap_fee, 0, @max_lp_fee)

    if calculate_swap_fee(protocol_fee, lp_fee) == swap_fee,
      do: {:ok, lp_fee},
      else: {:error, :no_lp_fee}
  end

  def lp_fee_for_swap_fee(_protocol_fee, _swap_fee), do: {:error, :no_lp_fee}

  # The swap fee never falls as the LP fee grows, so a binary search finds the
  # smallest LP fee in `low..high` whose swap fee reaches `swap_fee` (`high`
  # when none does).
  defp smallest_lp_fee_reaching(_protocol_fee, _swap_fee, low, high) when low >= high, do: low

  defp smallest_lp_fee_reaching(protocol_fee, swap_fee, low, high) do
    middle = div(low + high, 2)

    if calculate_swap_fee(protocol_fee, middle) >= swap_fee,
      do: smallest_lp_fee_reaching(protocol_fee, swap_fee, low, middle),
      else: smallest_lp_fee_reaching(protocol_fee, swap_fee, middle + 1, high)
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
