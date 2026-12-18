defmodule Uniswap.Contracts.V3Quoter do
  @moduledoc """
  Uniswap V3 `Quoter` lens contract (v3-periphery's first quoter).

  Declared non-view but usable under `eth_call`: it runs the swap, reverts
  with the result, catches it, and returns the amount as normal ABI output.
  `quoteExactInputSingle` / `quoteExactOutputSingle` take
  `(tokenIn, tokenOut, fee, amount, sqrtPriceLimitX96)` and return the
  amount out or in; `quoteExactInput` / `quoteExactOutput` take an encoded
  path.

  Deployed at the same address on Ethereum, Optimism, Polygon and Arbitrum,
  set as `default_address`. Chains deployed later have only `QuoterV2`.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v3-periphery", "lens/Quoter.sol/Quoter.json")
  @default_address "0xb27308f9F90D607463bb33eA1BeBb41C27CE5AB6"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
