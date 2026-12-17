defmodule Uniswap.Contracts.V4.UniversalRouter do
  @moduledoc """
  Uniswap Universal Router binding (V4 swap execution path).

  Only the `execute(bytes,bytes[],uint256)` and `execute(bytes,bytes[])` entry
  points are bound — enough to submit a `V4_SWAP` command. This is a
  hand-written minimal ABI (the Universal Router lives in a separate repo and is
  not fetched by `priv/fetch_abis.sh`); it deliberately omits the newer
  `minHopPriceX36` router fields that are absent from the deployed contract.

  The mainnet address is set as `default_address`; `uni_lp_manager` always passes
  `to:` explicitly from its per-chain registry.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("universal-router", "UniversalRouter.json")
  @default_address "0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
