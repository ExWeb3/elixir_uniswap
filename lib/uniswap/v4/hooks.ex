defmodule Uniswap.V4.Hooks do
  @moduledoc """
  Classification of a Uniswap V4 hook address's permissions.

  In V4 the hook contract's address low 14 bits encode which callbacks it
  implements (see `v4-core:src/libraries/Hooks.sol`). This module decodes those
  bits and decides whether a pool is safe to simulate off-chain.

  The four `*_RETURNS_DELTA` flags (bits 3..0) are the ones that let a hook change
  swap/liquidity amounts; a hook with any of them set cannot be simulated exactly.
  The remaining before/after callbacks can only revert, never change amounts, so
  they are safe to ignore when computing a pool's state off-chain.
  """

  import Bitwise

  alias Uniswap.V4.PoolKey

  @hook_flag_mask (1 <<< 14) - 1

  # bit position => permission atom (from v4-core Hooks.sol)
  @flags %{
    13 => :before_initialize,
    12 => :after_initialize,
    11 => :before_add_liquidity,
    10 => :after_add_liquidity,
    9 => :before_remove_liquidity,
    8 => :after_remove_liquidity,
    7 => :before_swap,
    6 => :after_swap,
    5 => :before_donate,
    4 => :after_donate,
    3 => :before_swap_returns_delta,
    2 => :after_swap_returns_delta,
    1 => :after_add_liquidity_returns_delta,
    0 => :after_remove_liquidity_returns_delta
  }

  # The bits that let a hook return a delta (change amounts): 3, 2, 1, 0.
  @returns_delta_mask 0b1111

  @doc """
  Returns the set of permission atoms encoded in a hook address's low 14 bits.

  The zero address (hookless pool) returns an empty set.
  """
  @spec permissions(String.t()) :: MapSet.t(atom())
  def permissions(hook_address) do
    bits = address_to_integer(hook_address) &&& @hook_flag_mask

    @flags
    |> Enum.filter(fn {bit, _atom} -> (bits >>> bit &&& 1) == 1 end)
    |> Enum.map(fn {_bit, atom} -> atom end)
    |> MapSet.new()
  end

  @doc """
  Whether a pool can be simulated off-chain with exact fidelity.

  True iff the hook address has none of the four returns-delta bits (0..3) set
  **and** the pool is not a dynamic-fee pool (`fee == 0x800000`). A hook that can
  change amounts, or a fee decided at swap time, makes off-chain math diverge from
  the chain.
  """
  @spec simulation_safe?(PoolKey.t()) :: boolean()
  def simulation_safe?(%PoolKey{hooks: hooks, fee: fee}) do
    no_returns_delta?(hooks) and fee != PoolKey.dynamic_fee_flag()
  end

  @doc """
  Whether a hook address has any of the four `*_RETURNS_DELTA` flags set.
  """
  @spec returns_delta?(String.t()) :: boolean()
  def returns_delta?(hook_address), do: not no_returns_delta?(hook_address)

  defp no_returns_delta?(hook_address) do
    (address_to_integer(hook_address) &&& @returns_delta_mask) == 0
  end

  defp address_to_integer(address) do
    address
    |> Ethers.Utils.hex_decode!()
    |> :binary.decode_unsigned()
  end
end
