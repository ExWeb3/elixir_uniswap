defmodule Uniswap.V4.PoolKey do
  @moduledoc """
  A Uniswap V4 `PoolKey` — the value that identifies a pool inside the singleton
  `PoolManager`.

  V4 has no per-pool contract and no factory: a pool is identified by the tuple
  `{currency0, currency1, fee, tickSpacing, hooks}` and its `PoolId` is
  `keccak256(abi.encode(poolKey))` (a 160-byte preimage — each field is one
  32-byte word).

  This type is protocol-pure: it holds raw addresses (checksummed strings), no
  application types. The zero address (`native_currency/0`) represents native ETH
  and always sorts as `currency_0`.
  """

  use TypedStruct

  @native_currency "0x0000000000000000000000000000000000000000"
  @dynamic_fee_flag 0x800000
  @max_static_fee 1_000_000
  @min_tick_spacing 1
  @max_tick_spacing 32_767

  typedstruct enforce: true do
    @typedoc "A Uniswap V4 pool key (raw addresses)."

    field :currency_0, String.t()
    field :currency_1, String.t()
    field :fee, non_neg_integer()
    field :tick_spacing, pos_integer()
    field :hooks, String.t()
  end

  @doc """
  The native-currency sentinel address (`address(0)`), representing native ETH.
  """
  @spec native_currency() :: String.t()
  def native_currency, do: @native_currency

  @doc """
  The dynamic-fee flag (`0x800000`); a pool with this `fee` sets its fee at swap
  time via a hook rather than statically.
  """
  @spec dynamic_fee_flag() :: 0x800000
  def dynamic_fee_flag, do: @dynamic_fee_flag

  @doc """
  Builds a `PoolKey`, sorting the two currencies numerically by address (the zero
  address — native ETH — always sorts as `currency_0`).

  Validates `fee <= 1_000_000` or `fee == 0x800000` (dynamic), and
  `tick_spacing in 1..32_767`.

  Returns `{:error, :currencies_equal | :invalid_fee | :invalid_tick_spacing}`
  on invalid input.
  """
  @spec new(String.t(), String.t(), non_neg_integer(), pos_integer(), String.t()) ::
          {:ok, t()}
          | {:error, :currencies_equal | :invalid_fee | :invalid_tick_spacing}
  def new(currency_a, currency_b, fee, tick_spacing, hooks \\ @native_currency) do
    with :ok <- validate_distinct(currency_a, currency_b),
         :ok <- validate_fee(fee),
         :ok <- validate_tick_spacing(tick_spacing) do
      {currency_0, currency_1} = sort_currencies(currency_a, currency_b)

      {:ok,
       %__MODULE__{
         currency_0: checksum(currency_0),
         currency_1: checksum(currency_1),
         fee: fee,
         tick_spacing: tick_spacing,
         hooks: checksum(hooks)
       }}
    end
  end

  @doc """
  Computes the pool's `PoolId` as a 32-byte binary:
  `keccak256(abi.encode(currency0, currency1, fee, tickSpacing, hooks))`.

  The preimage is 5 words of 32 bytes: the two currencies and `hooks` are
  right-aligned addresses, `fee` and `tickSpacing` are full words (tick spacing
  is always positive, so no sign extension arises).
  """
  @spec pool_id(t()) :: binary()
  def pool_id(%__MODULE__{} = pool_key) do
    preimage =
      address_word(pool_key.currency_0) <>
        address_word(pool_key.currency_1) <>
        <<pool_key.fee::signed-256>> <>
        <<pool_key.tick_spacing::signed-256>> <>
        address_word(pool_key.hooks)

    ExKeccak.hash_256(preimage)
  end

  @doc """
  The 5-tuple shape `Ethers` expects when a `PoolKey` appears in calldata (quoter,
  planner): `{currency0, currency1, fee, tickSpacing, hooks}`.
  """
  @spec to_tuple(t()) :: {String.t(), String.t(), non_neg_integer(), pos_integer(), String.t()}
  def to_tuple(%__MODULE__{} = pool_key) do
    {pool_key.currency_0, pool_key.currency_1, pool_key.fee, pool_key.tick_spacing,
     pool_key.hooks}
  end

  @doc """
  Whether `currency` is the native-currency sentinel (`address(0)`).
  """
  @spec native_currency?(String.t()) :: boolean()
  def native_currency?(currency), do: address_to_integer(currency) == 0

  # -- helpers ---------------------------------------------------------------

  defp validate_distinct(a, b) do
    if address_to_integer(a) == address_to_integer(b) do
      {:error, :currencies_equal}
    else
      :ok
    end
  end

  defp validate_fee(fee) when fee == @dynamic_fee_flag, do: :ok
  defp validate_fee(fee) when is_integer(fee) and fee >= 0 and fee <= @max_static_fee, do: :ok
  defp validate_fee(_fee), do: {:error, :invalid_fee}

  defp validate_tick_spacing(ts)
       when is_integer(ts) and ts >= @min_tick_spacing and ts <= @max_tick_spacing,
       do: :ok

  defp validate_tick_spacing(_ts), do: {:error, :invalid_tick_spacing}

  defp sort_currencies(a, b) do
    if address_to_integer(a) <= address_to_integer(b), do: {a, b}, else: {b, a}
  end

  defp address_word(address) do
    <<0::96, address_to_bytes(address)::binary-size(20)>>
  end

  defp address_to_bytes(address), do: Ethers.Utils.hex_decode!(address)

  defp address_to_integer(address), do: :binary.decode_unsigned(address_to_bytes(address))

  defp checksum(address), do: Ethers.Utils.to_checksum_address(address)
end
