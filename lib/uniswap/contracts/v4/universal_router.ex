defmodule Uniswap.Contracts.V4.UniversalRouter do
  @moduledoc """
  Uniswap Universal Router 2.1.2 binding: the swap entry point for V3 and V4
  (and V2) pools.

  A hand-written ABI of the router's `IUniversalRouter` functions at
  universal-router 2.1.2 (`contracts/interfaces/IUniversalRouter.sol`): the
  `execute(bytes,bytes[],uint256)` and `execute(bytes,bytes[])` entry points,
  plus `executeSigned` and `signedRouteContext`, which 2.1.2 adds. The Universal
  Router lives in its own repo and is not fetched by `priv/fetch_abis.sh`.

  `Uniswap.V4.Planner` builds the `execute` arguments: `V4_SWAP` plans and the
  `V3_SWAP_EXACT_IN` / `V3_SWAP_EXACT_OUT` commands, in the 2.1.2 input layout
  (with the per-hop `minHopPriceX36` limits). Universal Router 2.0 decodes a
  different layout; do not send these inputs to it.

  The Ethereum mainnet address is set as `default_address`; callers pass the
  per-chain address (`Uniswap.V4.Deployments.address(chain_id,
  :universal_router)`) as `to:`.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("universal-router", "UniversalRouter.json")
  @default_address "0x23617e59A5925b2A4Bf75d73ff6711cD0b29De85"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
