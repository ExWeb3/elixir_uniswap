defmodule Uniswap.Pool.State do
  @moduledoc """
  One Uniswap V4 or V3 pool's state: everything a swap, a liquidity change, a
  collect or a donation reads or writes, and nothing else.

  | Field | V3 source | V4 source |
  |---|---|---|
  | `fee` | `fee()` | `PoolKey.fee` (may be the dynamic-fee flag `0x800000`) |
  | `tick_spacing` | `tickSpacing()` | `PoolKey.tickSpacing` |
  | `protocol_fee` | `slot0.feeProtocol`: `{% 16, >> 4}`, denominators | `slot0.protocolFee`: `{& 0xFFF, >> 12}`, pips |
  | `sqrt_price_x96`, `tick` | `slot0` | `slot0` |
  | `liquidity` | `liquidity()` | `getLiquidity` |
  | `fee_growth_global_*_x128` | `feeGrowthGlobal0X128/1X128` | `getFeeGrowthGlobals` |
  | `ticks` | `ticks(t)` | `getTickInfo` |
  | `tick_bitmap` | `tickBitmap(w)` | `getTickBitmap` |
  | `positions` | `positions(key)` | `getPositionInfo` |

  In `protocol_fee` the first element applies to zero-for-one swaps (token0
  in), the second to one-for-zero swaps, in both versions. A V3 value is the
  denominator `n` of a `1/n` cut of the swap fee (0 or 4..10); a V4 value is in
  pips of the input (at most 1,000).

  Not modelled, by design:

    * **the V4 LP fee of a dynamic-fee pool** — the pool's hook sets it
      (`updateDynamicLPFee`) and may override it per swap; a swap on such a
      pool passes the fee in (`lp_fee_override`);
    * **accrued protocol fees** — each operation returns its protocol cut;
    * **V3's oracle** — observations and the tick and seconds accumulators.

  `sqrt_price_x96 == 0` means the pool is not initialized. Tick keys are
  integers and position keys are `t:Uniswap.Pool.Position.key/0`. A cleared
  tick, a zero bitmap word and an empty position are not stored, as they read
  the same as unset storage, so equal pools give equal structs.
  """

  use TypedStruct

  import Bitwise

  alias Uniswap.Pool.{Position, Tick}
  alias Uniswap.Tick.Bitmap
  alias Uniswap.V4.ProtocolFee

  @v3_max_fee 999_999
  @v3_max_tick_spacing 16_383
  @v4_max_lp_fee 1_000_000
  @v4_max_tick_spacing 32_767
  @v4_dynamic_fee_flag 0x800000
  @v3_fee_protocol_mask 0xF
  @v3_fee_protocol_shift 4
  @uint8_max 0xFF
  @uint24_max 0xFFFFFF

  @typedoc """
  `{zero_for_one, one_for_zero}`: V3 denominators (`0` or `4..10`, 4 bits
  each in `slot0`), V4 pips (at most 1,000, 12 bits each).
  """
  @type protocol_fee :: {ProtocolFee.fee(), ProtocolFee.fee()}

  typedstruct enforce: true do
    @typedoc "A pool's state."

    field :version, :v3 | :v4
    field :tick_spacing, pos_integer()
    field :fee, non_neg_integer()
    field :protocol_fee, protocol_fee(), default: {0, 0}
    field :sqrt_price_x96, non_neg_integer(), default: 0
    field :tick, integer(), default: 0
    field :liquidity, non_neg_integer(), default: 0
    field :fee_growth_global_0_x128, non_neg_integer(), default: 0
    field :fee_growth_global_1_x128, non_neg_integer(), default: 0
    field :ticks, Tick.ticks(), default: %{}
    field :tick_bitmap, Bitmap.t(), default: %{}
    field :positions, %{Position.key() => Position.t()}, default: %{}
  end

  @doc """
  A new, uninitialized pool.

  Validates the parameters as the deployer does: V3's factory requires
  `fee < 1_000_000` and `0 < tick_spacing < 16_384`; V4's `PoolManager`
  requires `1 <= tick_spacing <= 32_767` and a fee of at most 1,000,000 pips
  or the dynamic-fee flag `0x800000`. A version other than `:v3` or `:v4` is
  `{:error, :invalid_version}`.

  ## Examples

      iex> {:ok, state} = Uniswap.Pool.State.new(:v3, 60, 3_000)
      iex> {state.sqrt_price_x96, state.liquidity}
      {0, 0}

      iex> Uniswap.Pool.State.new(:v4, 0, 3_000)
      {:error, :invalid_tick_spacing}
  """
  @spec new(:v3 | :v4, pos_integer(), non_neg_integer()) ::
          {:ok, t()} | {:error, :invalid_version | :invalid_tick_spacing | :invalid_fee}
  def new(version, tick_spacing, fee) when version in [:v3, :v4] do
    cond do
      not valid_tick_spacing?(version, tick_spacing) -> {:error, :invalid_tick_spacing}
      not valid_fee?(version, fee) -> {:error, :invalid_fee}
      true -> {:ok, %__MODULE__{version: version, tick_spacing: tick_spacing, fee: fee}}
    end
  end

  def new(_version, _tick_spacing, _fee), do: {:error, :invalid_version}

  @doc """
  Whether the pool has been initialized (its price is set).
  """
  @spec initialized?(t()) :: boolean()
  def initialized?(%__MODULE__{sqrt_price_x96: sqrt_price_x96}), do: sqrt_price_x96 != 0

  @doc """
  Whether the pool is a V4 dynamic-fee pool, whose LP fee is not part of
  this state.
  """
  @spec dynamic_fee?(t()) :: boolean()
  def dynamic_fee?(%__MODULE__{version: :v4, fee: @v4_dynamic_fee_flag}), do: true
  def dynamic_fee?(%__MODULE__{}), do: false

  @doc """
  The fee-growth globals, `{token0, token1}`.
  """
  @spec fee_growth_globals(t()) :: Tick.fee_growth()
  def fee_growth_globals(%__MODULE__{} = state),
    do: {state.fee_growth_global_0_x128, state.fee_growth_global_1_x128}

  @doc """
  A tick's state (`ticks` / `getTickInfo`); an uninitialized tick reads as
  zeros.
  """
  @spec tick_info(t(), integer()) :: Tick.t()
  def tick_info(%__MODULE__{ticks: ticks}, tick) when is_integer(tick), do: Tick.get(ticks, tick)

  @doc """
  A word of the tick bitmap (`tickBitmap` / `getTickBitmap`).
  """
  @spec tick_bitmap_word(t(), integer()) :: non_neg_integer()
  def tick_bitmap_word(%__MODULE__{tick_bitmap: bitmap}, word) when is_integer(word),
    do: Map.get(bitmap, word, 0)

  @doc """
  A position's state (`positions` / `getPositionInfo`); a position that was
  never created, or reads as empty, is all zeros. V3 positions take the
  default (zero) salt.
  """
  @spec position(t(), Position.owner(), integer(), integer(), Position.salt()) :: Position.t()
  def position(
        %__MODULE__{positions: positions},
        owner,
        tick_lower,
        tick_upper,
        salt \\ <<0::256>>
      )
      when is_integer(tick_lower) and is_integer(tick_upper) and is_binary(salt) do
    Map.get(positions, {owner, tick_lower, tick_upper, salt}, %Position{})
  end

  @doc """
  Converts the protocol fee as `slot0` stores it to the `protocol_fee` tuple:
  V3's `uint8 feeProtocol` (`{% 16, >> 4}`), V4's `uint24 protocolFee`
  (`{& 0xFFF, >> 12}`). A value its type cannot hold is
  `{:error, :invalid_protocol_fee}`; the values are not checked further (see
  `Uniswap.Pool.set_protocol_fee/2`).

  ## Examples

      iex> Uniswap.Pool.State.unpack_protocol_fee(:v3, 0x54)
      {:ok, {4, 5}}

      iex> Uniswap.Pool.State.unpack_protocol_fee(:v4, 0x3E8_1F4)
      {:ok, {500, 1000}}

      iex> Uniswap.Pool.State.unpack_protocol_fee(:v4, 0x1000000)
      {:error, :invalid_protocol_fee}
  """
  @spec unpack_protocol_fee(:v3 | :v4, non_neg_integer()) ::
          {:ok, protocol_fee()} | {:error, :invalid_protocol_fee}
  def unpack_protocol_fee(:v3, packed) when packed in 0..@uint8_max,
    do: {:ok, {packed &&& @v3_fee_protocol_mask, packed >>> @v3_fee_protocol_shift}}

  def unpack_protocol_fee(:v4, packed) when packed in 0..@uint24_max,
    do: {:ok, ProtocolFee.unpack(packed)}

  def unpack_protocol_fee(_version, _packed), do: {:error, :invalid_protocol_fee}

  @doc """
  The protocol fee as `slot0` stores it; the inverse of
  `unpack_protocol_fee/2`.
  """
  @spec packed_protocol_fee(t()) :: non_neg_integer()
  def packed_protocol_fee(%__MODULE__{version: :v3, protocol_fee: {fee_0, fee_1}}),
    do: fee_0 + (fee_1 <<< @v3_fee_protocol_shift)

  def packed_protocol_fee(%__MODULE__{version: :v4, protocol_fee: fees}),
    do: ProtocolFee.pack(fees)

  defp valid_tick_spacing?(:v3, spacing), do: spacing in 1..@v3_max_tick_spacing
  defp valid_tick_spacing?(:v4, spacing), do: spacing in 1..@v4_max_tick_spacing

  defp valid_fee?(:v3, fee), do: fee in 0..@v3_max_fee
  defp valid_fee?(:v4, fee), do: fee in 0..@v4_max_lp_fee or fee == @v4_dynamic_fee_flag
end
