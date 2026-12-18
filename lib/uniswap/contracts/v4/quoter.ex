defmodule Uniswap.Contracts.V4.Quoter do
  @moduledoc """
  Uniswap V4 `V4Quoter` lens contract.

  Declared non-view but usable under `eth_call`: it reverts internally, catches,
  and returns `(amount, gasEstimate)` as normal ABI output. Exposes
  `quoteExactInputSingle` / `quoteExactOutputSingle`, which take a
  `{poolKey, zeroForOne, exactAmount, hookData}` params tuple, and the
  multi-hop `quoteExactInput` / `quoteExactOutput`, which take
  `{exactCurrency, path, exactAmount}`. There is no price-limit parameter
  (unlike V3). `msgSender()` returns the caller of the quote, for hooks that
  read it.

  The ABI is v4-periphery's `V4Quoter`, whose external interface matches the
  deployments Uniswap lists today. The Ethereum mainnet address is set as
  `default_address`; callers pass the per-chain address
  (`Uniswap.V4.Deployments.address(chain_id, :quoter)`) as `to:`.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v4-periphery", "V4Quoter.sol/V4Quoter.json")
  @default_address "0x99bd42B2B22e531f283b7F8a86dFf631EB16A9D1"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
