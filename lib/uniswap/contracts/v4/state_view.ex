defmodule Uniswap.Contracts.V4.StateView do
  @moduledoc """
  Uniswap V4 `StateView` lens contract.

  A read-only view over the singleton `PoolManager`'s storage (via `extsload`)
  exposing pool slot0, fee growth, liquidity, tick, and position data keyed by
  `PoolId`. Multicall-friendly; the primary read path for V4 pools.

  The mainnet address is set as `default_address`; `uni_lp_manager` always passes
  `to:` explicitly from its per-chain registry, so the default is a convenience
  only.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v4-periphery", "StateView.sol/StateView.json")
  @default_address "0x7fFE42C4a5DEeA5b0feC41C94C136Cf115597227"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
