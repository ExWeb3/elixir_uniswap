defmodule Uniswap.Pool.Tick do
  @moduledoc """
  An initialized tick of a pool and the functions that change it: `Tick`
  (v3-core `contracts/libraries/Tick.sol` at `v1.0.0`) and the tick functions
  of v4-core's `Pool` (`src/libraries/Pool.sol` at `v4.0.0`).

  Only the fields fee accounting needs are kept: gross and net liquidity and
  the two fee-growth-outside accumulators. V3's oracle fields
  (`tickCumulativeOutside`, `secondsPerLiquidityOutsideX128`, `secondsOutside`)
  are not modelled. V3's `initialized` flag equals `liquidity_gross != 0`.

  The functions work on the pool's tick map, `%{tick => t()}`. A tick missing
  from the map reads as all zeros, as an unset storage slot does.
  """

  use TypedStruct

  import Bitwise

  alias Uniswap.Math.{FullMath, LiquidityMath}

  @min_tick -887_272
  @max_tick 887_272
  @uint128_max (1 <<< 128) - 1
  @int128_min -(1 <<< 127)
  @int128_max (1 <<< 127) - 1

  typedstruct do
    @typedoc "An initialized tick."

    field :liquidity_gross, non_neg_integer(), default: 0
    field :liquidity_net, integer(), default: 0
    field :fee_growth_outside_0_x128, non_neg_integer(), default: 0
    field :fee_growth_outside_1_x128, non_neg_integer(), default: 0
  end

  @typedoc "Tick index to tick."
  @type ticks :: %{optional(integer()) => t()}

  @typedoc "The two fee-growth globals, `{token0, token1}`, Q128.128."
  @type fee_growth :: {non_neg_integer(), non_neg_integer()}

  @doc """
  The tick at `tick`, or an all-zero tick if it is not initialized.
  """
  @spec get(ticks(), integer()) :: t()
  def get(ticks, tick) when is_map(ticks) and is_integer(tick) do
    case ticks do
      %{^tick => info} -> info
      _ -> %__MODULE__{}
    end
  end

  @doc """
  The largest gross liquidity a tick may hold for `tick_spacing`
  (`tickSpacingToMaxLiquidityPerTick`).

  The versions count usable ticks differently: v3-core truncates both ends of
  the range towards zero, v4-core rounds the lower end towards negative
  infinity. For a spacing that does not divide 887,272 (60, for example) V4
  counts one more tick and allows slightly less liquidity per tick.

  ## Examples

      iex> Uniswap.Pool.Tick.max_liquidity_per_tick(:v3, 60)
      11_505_743_598_341_114_571_880_798_222_544_994

      iex> Uniswap.Pool.Tick.max_liquidity_per_tick(:v4, 60)
      11_505_354_575_363_080_317_263_139_282_924_270
  """
  @spec max_liquidity_per_tick(:v3 | :v4, pos_integer()) :: pos_integer()
  def max_liquidity_per_tick(:v3, tick_spacing)
      when is_integer(tick_spacing) and tick_spacing > 0 do
    min_tick = div(@min_tick, tick_spacing) * tick_spacing
    max_tick = div(@max_tick, tick_spacing) * tick_spacing
    div(@uint128_max, div(max_tick - min_tick, tick_spacing) + 1)
  end

  def max_liquidity_per_tick(:v4, tick_spacing)
      when is_integer(tick_spacing) and tick_spacing > 0 do
    min_tick = div(@min_tick, tick_spacing) - if(rem(@min_tick, tick_spacing) < 0, do: 1, else: 0)
    max_tick = div(@max_tick, tick_spacing)
    div(@uint128_max, max_tick - min_tick + 1)
  end

  @doc """
  Fee growth per unit of liquidity inside `[tick_lower, tick_upper)`, given the
  current tick and the fee-growth globals (`getFeeGrowthInside`). Wrapping
  `uint256` arithmetic; the result is only meaningful as a difference.

  v3-core and v4-core write this differently but agree on every input.
  """
  @spec fee_growth_inside(ticks(), integer(), integer(), integer(), fee_growth()) :: fee_growth()
  def fee_growth_inside(ticks, tick_lower, tick_upper, tick_current, {global_0, global_1}) do
    lower = get(ticks, tick_lower)
    upper = get(ticks, tick_upper)

    cond do
      tick_current < tick_lower ->
        {FullMath.sub_u256(lower.fee_growth_outside_0_x128, upper.fee_growth_outside_0_x128),
         FullMath.sub_u256(lower.fee_growth_outside_1_x128, upper.fee_growth_outside_1_x128)}

      tick_current >= tick_upper ->
        {FullMath.sub_u256(upper.fee_growth_outside_0_x128, lower.fee_growth_outside_0_x128),
         FullMath.sub_u256(upper.fee_growth_outside_1_x128, lower.fee_growth_outside_1_x128)}

      true ->
        {FullMath.sub_u256(
           global_0,
           lower.fee_growth_outside_0_x128 + upper.fee_growth_outside_0_x128
         ),
         FullMath.sub_u256(
           global_1,
           lower.fee_growth_outside_1_x128 + upper.fee_growth_outside_1_x128
         )}
    end
  end

  @doc """
  Adds `liquidity_delta` to the tick at `tick` (`Tick.update` in v3-core,
  `Pool.updateTick` in v4-core).

  `upper?` says whether `tick` is the upper tick of the position: its net
  liquidity moves the other way. A tick that becomes initialized takes the
  fee-growth globals as its outside values if it is at or below
  `tick_current`, else zero (all growth so far is assumed to be below it).

  With `max_liquidity` the gross liquidity is checked against it right after
  the addition, as v3-core does (`:tick_liquidity_overflow`, `LO`); v4-core
  checks it in `modifyLiquidity` after both ticks are updated, so pass `nil`.

  Returns `{:ok, ticks, flipped?, liquidity_gross_after}`, where `flipped?`
  says whether the tick went from uninitialized to initialized or back. The
  tick is left in the map even when its gross liquidity is zero; the caller
  clears it (`clear/2`) after the position update, as the contracts do.
  """
  @spec update(
          ticks(),
          integer(),
          integer(),
          integer(),
          fee_growth(),
          boolean(),
          non_neg_integer() | nil
        ) ::
          {:ok, ticks(), boolean(), non_neg_integer()}
          | {:error,
             :liquidity_underflow
             | :liquidity_overflow
             | :liquidity_net_overflow
             | :tick_liquidity_overflow}
  def update(
        ticks,
        tick,
        tick_current,
        liquidity_delta,
        {global_0, global_1},
        upper?,
        max_liquidity \\ nil
      )
      when is_boolean(upper?) do
    info = get(ticks, tick)
    gross_before = info.liquidity_gross

    net_after =
      if upper?,
        do: info.liquidity_net - liquidity_delta,
        else: info.liquidity_net + liquidity_delta

    with {:ok, gross_after} <- LiquidityMath.add_delta(gross_before, liquidity_delta),
         :ok <- check_max_liquidity(gross_after, max_liquidity),
         :ok <- check_int128(net_after) do
      info =
        if gross_before == 0 and tick <= tick_current do
          # By convention all growth before a tick was initialized happened
          # below it.
          %{info | fee_growth_outside_0_x128: global_0, fee_growth_outside_1_x128: global_1}
        else
          info
        end

      info = %{info | liquidity_gross: gross_after, liquidity_net: net_after}
      flipped? = gross_after == 0 != (gross_before == 0)
      {:ok, Map.put(ticks, tick, info), flipped?, gross_after}
    end
  end

  @doc """
  Removes the tick at `tick` (`Tick.clear`, `Pool.clearTick`).
  """
  @spec clear(ticks(), integer()) :: ticks()
  def clear(ticks, tick), do: Map.delete(ticks, tick)

  @doc """
  Crosses the tick at `tick` during a swap (`Tick.cross`, `Pool.crossTick`):
  flips its fee-growth-outside values against the running globals and returns
  its net liquidity.
  """
  @spec cross(ticks(), integer(), fee_growth()) :: {ticks(), integer()}
  def cross(ticks, tick, {global_0, global_1}) do
    info = get(ticks, tick)

    info = %{
      info
      | fee_growth_outside_0_x128: FullMath.sub_u256(global_0, info.fee_growth_outside_0_x128),
        fee_growth_outside_1_x128: FullMath.sub_u256(global_1, info.fee_growth_outside_1_x128)
    }

    {Map.put(ticks, tick, info), info.liquidity_net}
  end

  defp check_max_liquidity(_gross, nil), do: :ok
  defp check_max_liquidity(gross, max) when gross > max, do: {:error, :tick_liquidity_overflow}
  defp check_max_liquidity(_gross, _max), do: :ok

  defp check_int128(net) when net < @int128_min or net > @int128_max,
    do: {:error, :liquidity_net_overflow}

  defp check_int128(_net), do: :ok
end
