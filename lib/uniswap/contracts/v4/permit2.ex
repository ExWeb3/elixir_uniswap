defmodule Uniswap.Contracts.V4.Permit2 do
  @moduledoc """
  Permit2 `IAllowanceTransfer` binding (canonical address on every chain).

  V4 ERC20 settlement flows through Permit2: the posm (and Universal Router)
  have no direct `transferFrom` path for user payments. This is a hand-written
  minimal ABI (`approve`, `allowance`, `permit`) — Permit2 lives in a separate
  repo and is not fetched by `priv/fetch_abis.sh`.
  """

  import Uniswap.Contracts.Utils

  @abi_file abi_path("permit2", "IAllowanceTransfer.json")
  @default_address "0x000000000022D473030F116dDEE9F6B43aC78BA3"

  use Ethers.Contract, abi_file: @abi_file, default_address: @default_address
end
