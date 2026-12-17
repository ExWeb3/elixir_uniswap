defmodule Uniswap.Contracts.V4.PoolManager do
  @moduledoc """
  Uniswap V4 singleton `PoolManager` contract.

  All V4 pools live inside this one contract in `mapping(PoolId => Pool.State)`.
  Bound here primarily for `initialize`, the `Initialize` / `ModifyLiquidity` /
  `Swap` events, and `extsload` (a fallback for the `StateView` lens).

  The mainnet address is set as `default_address`; `uni_lp_manager` always passes
  `to:` explicitly from its per-chain registry.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v4-core", "PoolManager.sol/PoolManager.json")
  @default_address "0x000000000004444c5dc75cB358380D2e3dE08A90"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
