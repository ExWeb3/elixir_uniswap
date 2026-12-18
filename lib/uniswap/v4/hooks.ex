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

  # permission atom => its flag (`Hooks.sol`'s `*_FLAG = 1 << bit`)
  @flag Map.new(@flags, fn {bit, permission} -> {permission, 1 <<< bit} end)

  # The bits that let a hook return a delta (change amounts): 3, 2, 1, 0.
  @returns_delta_mask 0b1111

  @swap_returns_delta_mask @flag.before_swap_returns_delta ||| @flag.after_swap_returns_delta

  @liquidity_returns_delta_mask @flag.after_add_liquidity_returns_delta |||
                                  @flag.after_remove_liquidity_returns_delta

  # Each returns-delta flag and the flag of the callback it returns from
  # (`Hooks.isValidHookAddress`).
  @delta_callbacks [
    {@flag.before_swap_returns_delta, @flag.before_swap},
    {@flag.after_swap_returns_delta, @flag.after_swap},
    {@flag.after_add_liquidity_returns_delta, @flag.after_add_liquidity},
    {@flag.after_remove_liquidity_returns_delta, @flag.after_remove_liquidity}
  ]

  @max_uint24 (1 <<< 24) - 1

  @typedoc """
  A hook permission: a callback the `PoolManager` calls on a hooks contract
  whose address has the permission's flag (`1 << bit`) set in its low 14 bits.

  | Bit | Permission |
  |---|---|
  | 13 | `:before_initialize` |
  | 12 | `:after_initialize` |
  | 11 | `:before_add_liquidity` |
  | 10 | `:after_add_liquidity` |
  | 9 | `:before_remove_liquidity` |
  | 8 | `:after_remove_liquidity` |
  | 7 | `:before_swap` |
  | 6 | `:after_swap` |
  | 5 | `:before_donate` |
  | 4 | `:after_donate` |
  | 3 | `:before_swap_returns_delta` |
  | 2 | `:after_swap_returns_delta` |
  | 1 | `:after_add_liquidity_returns_delta` |
  | 0 | `:after_remove_liquidity_returns_delta` |
  """
  @type permission ::
          :before_initialize
          | :after_initialize
          | :before_add_liquidity
          | :after_add_liquidity
          | :before_remove_liquidity
          | :after_remove_liquidity
          | :before_swap
          | :after_swap
          | :before_donate
          | :after_donate
          | :before_swap_returns_delta
          | :after_swap_returns_delta
          | :after_add_liquidity_returns_delta
          | :after_remove_liquidity_returns_delta

  @typedoc """
  A hooks contract address: a hex string of 40 digits in any case, with or
  without a `0x` prefix, or the address's 20 bytes.
  """
  @type hooks_address :: String.t() | <<_::160>>

  @doc """
  Returns the set of permission atoms encoded in a hook address's low 14 bits.

  The zero address (hookless pool) returns an empty set. Raises on a value
  that is not hex; `decode_permissions/1` returns an error instead.
  """
  @spec permissions(String.t()) :: MapSet.t(permission())
  def permissions(hook_address) do
    hook_address
    |> address_to_integer()
    |> to_permissions()
  end

  @doc """
  The set of permissions a hooks address encodes in its low 14 bits, or
  `{:error, :invalid_address}` for a value that is not an address
  (`t:hooks_address/0`).

  The zero address (no hooks) has none.

  ## Examples

      iex> Uniswap.V4.Hooks.decode_permissions("0x0000000000000000000000000000000000000080")
      {:ok, MapSet.new([:before_swap])}

      iex> Uniswap.V4.Hooks.decode_permissions("0x0080")
      {:error, :invalid_address}
  """
  @spec decode_permissions(hooks_address()) ::
          {:ok, MapSet.t(permission())} | {:error, :invalid_address}
  def decode_permissions(hooks_address) do
    with {:ok, address} <- parse_address(hooks_address), do: {:ok, to_permissions(address)}
  end

  @doc """
  Whether the hooks address sets the flag of `permission` (`Hooks.hasPermission`).

  `false` for a value that is not an address (`t:hooks_address/0`) or not a
  `t:permission/0`.

  ## Examples

      iex> Uniswap.V4.Hooks.has_permission?("0x0000000000000000000000000000000000000080", :before_swap)
      true

      iex> Uniswap.V4.Hooks.has_permission?("0x0000000000000000000000000000000000000080", :after_swap)
      false
  """
  @spec has_permission?(hooks_address(), permission()) :: boolean()
  def has_permission?(hooks_address, permission) do
    case Map.fetch(@flag, permission) do
      {:ok, flag} -> any_flag?(hooks_address, flag)
      :error -> false
    end
  end

  @doc """
  Whether the hook may return a delta from a swap: the address sets
  `before_swap_returns_delta` (bit 3) or `after_swap_returns_delta` (bit 2).

  `false` for a value that is not an address (`t:hooks_address/0`).
  """
  @spec swap_returns_delta?(hooks_address()) :: boolean()
  def swap_returns_delta?(hooks_address), do: any_flag?(hooks_address, @swap_returns_delta_mask)

  @doc """
  Whether the hook may return a delta from adding or removing liquidity: the
  address sets `after_add_liquidity_returns_delta` (bit 1) or
  `after_remove_liquidity_returns_delta` (bit 0).

  `false` for a value that is not an address (`t:hooks_address/0`).
  """
  @spec liquidity_returns_delta?(hooks_address()) :: boolean()
  def liquidity_returns_delta?(hooks_address),
    do: any_flag?(hooks_address, @liquidity_returns_delta_mask)

  @doc """
  Whether a pool with this hooks address and `fee` passes v4-core's
  `Hooks.isValidHookAddress`, which `PoolManager.initialize` checks:

    * a returns-delta flag needs the flag of the callback it returns from:
      `before_swap_returns_delta` needs `before_swap`, `after_swap_returns_delta`
      needs `after_swap`, `after_add_liquidity_returns_delta` needs
      `after_add_liquidity` and `after_remove_liquidity_returns_delta` needs
      `after_remove_liquidity`;
    * the zero address (no hooks) is valid only when the fee is not dynamic;
    * any other address needs at least one flag in its low 14 bits, or a
      dynamic fee.

  A fee is dynamic only when it equals the dynamic-fee flag `0x800000` exactly
  (`LPFeeLibrary.isDynamicFee`): `0x800000 ||| 3_000` is not. The fee is not
  otherwise checked here; `PoolManager` validates a static fee on its own.

  `false` for a value that is not an address (`t:hooks_address/0`) or a fee
  that is not a `uint24`.

  ## Examples

      iex> Uniswap.V4.Hooks.valid_hook_address?("0x0000000000000000000000000000000000000088", 3_000)
      true

      iex> Uniswap.V4.Hooks.valid_hook_address?("0x0000000000000000000000000000000000000008", 3_000)
      false

      iex> Uniswap.V4.Hooks.valid_hook_address?("0x0000000000000000000000000000000000000000", 0x800000)
      false
  """
  @spec valid_hook_address?(hooks_address(), non_neg_integer()) :: boolean()
  def valid_hook_address?(hooks_address, fee) when fee in 0..@max_uint24 do
    case parse_address(hooks_address) do
      {:ok, address} -> deltas_have_callbacks?(address) and valid_fee_for?(address, fee)
      {:error, :invalid_address} -> false
    end
  end

  def valid_hook_address?(_hooks_address, _fee), do: false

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

  defp to_permissions(address) do
    bits = address &&& @hook_flag_mask

    @flags
    |> Enum.filter(fn {bit, _atom} -> (bits >>> bit &&& 1) == 1 end)
    |> Enum.map(fn {_bit, atom} -> atom end)
    |> MapSet.new()
  end

  # Whether an address sets any flag of `mask`; false for a value that is not an
  # address.
  defp any_flag?(hooks_address, mask) do
    case parse_address(hooks_address) do
      {:ok, address} -> (address &&& mask) != 0
      {:error, :invalid_address} -> false
    end
  end

  defp deltas_have_callbacks?(address) do
    Enum.all?(@delta_callbacks, fn {delta, callback} ->
      (address &&& delta) == 0 or (address &&& callback) != 0
    end)
  end

  defp valid_fee_for?(0, fee), do: fee != PoolKey.dynamic_fee_flag()

  defp valid_fee_for?(address, fee),
    do: (address &&& @hook_flag_mask) != 0 or fee == PoolKey.dynamic_fee_flag()

  defp parse_address(<<"0x", hex::binary-size(40)>>), do: decode_hex_address(hex)
  defp parse_address(<<"0X", hex::binary-size(40)>>), do: decode_hex_address(hex)
  defp parse_address(<<hex::binary-size(40)>>), do: decode_hex_address(hex)
  defp parse_address(<<raw::binary-size(20)>>), do: {:ok, :binary.decode_unsigned(raw)}
  defp parse_address(_other), do: {:error, :invalid_address}

  defp decode_hex_address(hex) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, raw} -> {:ok, :binary.decode_unsigned(raw)}
      :error -> {:error, :invalid_address}
    end
  end

  defp address_to_integer(address) do
    address
    |> Ethers.Utils.hex_decode!()
    |> :binary.decode_unsigned()
  end
end
