defmodule Uniswap.Pool.Position do
  @moduledoc """
  A liquidity position's core state: `Position.Info` (v3-core
  `contracts/libraries/Position.sol` at `v1.0.0`) and `Position.State`
  (v4-core `src/libraries/Position.sol` at `v4.0.0`).

  A pool keeps its positions in `Uniswap.Pool.State`, keyed as the contracts
  key them: by owner and range in V3, and by owner, range and salt in V4
  (`t:key/0`). V3 positions use the zero salt.

  `tokens_owed_0` and `tokens_owed_1` exist only in V3, where fees and burned
  principal accrue in the position until `Uniswap.Pool.collect/6`. V4 keeps no
  owed amounts: every change of a position pays its fees out, so they stay
  zero.
  """

  use TypedStruct

  @zero_salt <<0::256>>

  @typedoc "A position's owner: any term, typically the owner's address."
  @type owner :: term()

  @typedoc "A position salt, a V4 `bytes32`. V3 positions use the zero salt."
  @type salt :: <<_::256>>

  @typedoc """
  A position's key in `Uniswap.Pool.State`: `{owner, tick_lower, tick_upper,
  salt}`, the fields the contracts hash into a position key.
  """
  @type key :: {owner(), integer(), integer(), salt()}

  typedstruct do
    @typedoc "A position's core state."

    field :liquidity, non_neg_integer(), default: 0
    field :fee_growth_inside_0_last_x128, non_neg_integer(), default: 0
    field :fee_growth_inside_1_last_x128, non_neg_integer(), default: 0
    field :tokens_owed_0, non_neg_integer(), default: 0
    field :tokens_owed_1, non_neg_integer(), default: 0
  end

  @doc """
  Whether the position reads as an unset storage slot (every field zero,
  as `%Uniswap.Pool.Position{}`).
  """
  @spec empty?(t()) :: boolean()
  def empty?(%__MODULE__{} = position), do: position == %__MODULE__{}

  @doc """
  The zero salt (`bytes32(0)`): V4's default, and the only salt of a V3
  position.
  """
  @spec zero_salt() :: salt()
  def zero_salt, do: @zero_salt
end
