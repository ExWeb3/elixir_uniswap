defmodule Uniswap.Contracts.QuoterV2 do
  @moduledoc """
  Uniswap V3 `QuoterV2` lens contract (v3-periphery).

  Declared non-view but usable under `eth_call`: it runs the swap, reverts with
  the result, catches it, and returns it as normal ABI output. Each quote
  function returns four values: the quoted amount (out for an exact input, in
  for an exact output), the price after the swap, the initialized ticks crossed,
  and a gas estimate.

    * `quoteExactInputSingle` / `quoteExactOutputSingle` take one params struct,
      passed as a tuple. Exact input is `{tokenIn, tokenOut, amountIn, fee,
      sqrtPriceLimitX96}`, exact output is `{tokenIn, tokenOut, amount, fee,
      sqrtPriceLimitX96}` (`amount` is the amount out). They return
      `(amountOut | amountIn, sqrtPriceX96After, initializedTicksCrossed,
      gasEstimate)`.
    * `quoteExactInput` / `quoteExactOutput` take an encoded path and an amount.
      They return `(amountOut | amountIn, sqrtPriceX96AfterList,
      initializedTicksCrossedList, gasEstimate)`, the lists holding one entry
      per pool on the path.

  The Ethereum mainnet address is set as `default_address`; callers pass the
  per-chain address (`Uniswap.V3.Deployments.address(chain_id, :quoter)`) as
  `to:`.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v3-periphery", "lens/QuoterV2.sol/QuoterV2.json")
  @default_address "0x61fFE014bA17989E743c5F6cB21bF9697530B21e"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
