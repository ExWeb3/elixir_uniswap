defmodule Uniswap.Contracts.V4.PositionManager do
  @moduledoc """
  Uniswap V4 `PositionManager` ("posm") contract.

  The concrete contract binding, so ERC721 (`ownerOf`), the position lenses
  (`getPoolAndPositionInfo`, `getPositionLiquidity`, `positionInfo`, `poolKeys`,
  `nextTokenId`), and the command-driven write entry point
  (`modifyLiquidities`, `multicall`, `permit`) are all available.

  The mainnet address is set as `default_address`; `uni_lp_manager` always passes
  `to:` explicitly from its per-chain registry.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v4-periphery", "PositionManager.sol/PositionManager.json")
  @default_address "0xbD216513d74C8cf14cf4747E6AaA6420FF64ee9e"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
