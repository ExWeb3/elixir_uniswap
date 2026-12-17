defmodule Uniswap.Contracts.V4.Quoter do
  @moduledoc """
  Uniswap V4 `V4Quoter` lens contract.

  Declared non-view but usable under `eth_call`: it reverts internally, catches,
  and returns `(amount, gasEstimate)` as normal ABI output. Exposes
  `quoteExactInputSingle` / `quoteExactOutputSingle` (and the multi-hop
  variants, unused here). There is no price-limit parameter (unlike V3).

  The mainnet address is set as `default_address`; `uni_lp_manager` always passes
  `to:` explicitly from its per-chain registry.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("v4-periphery", "V4Quoter.sol/V4Quoter.json")
  @default_address "0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
