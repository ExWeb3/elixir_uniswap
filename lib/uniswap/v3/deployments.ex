defmodule Uniswap.V3.Deployments do
  @moduledoc """
  Canonical Uniswap V3 contract deployment addresses, per chain.

  Sourced from Uniswap's official per-chain V3 deployment pages and its
  deployments feed, captured 2026-12. The table holds the contracts Uniswap
  directs integrators to:

    * `:factory`: the `UniswapV3Factory`. It creates pools and finds them with
      `getPool(tokenA, tokenB, fee)`. Binding: `Uniswap.Contracts.V3Factory`.
    * `:position_manager`: the `NonfungiblePositionManager`. It mints, adds to,
      removes from, collects the fees of and burns liquidity positions, each an
      ERC-721 token. Binding: `Uniswap.Contracts.NonfungiblePositionManager`.
    * `:quoter`: `QuoterV2`, for swap quotes under `eth_call`. Binding:
      `Uniswap.Contracts.QuoterV2`.
    * `:universal_router`: the `UniversalRouter`, the swap entry point (its
      `V3_SWAP_EXACT_IN` / `V3_SWAP_EXACT_OUT` commands, built by
      `Uniswap.V4.Planner.v3_swap_exact_in/4` and `v3_swap_exact_out/4`). It is
      Universal Router 2.1.2, the version Uniswap directs integrators to, at the
      same address as in `Uniswap.V4.Deployments`. Its V3 swap inputs end with a
      per-hop `minHopPriceX36` array; the per-chain V3 pages still list
      Universal Router 2.0, which decodes a different layout. Binding:
      `Uniswap.Contracts.V4.UniversalRouter`.
    * `:permit2`: `Permit2`, at the same address on every chain. The Universal
      Router pulls ERC20 tokens through it: a token is approved to Permit2 once,
      and Permit2 then grants the router an allowance. Binding:
      `Uniswap.Contracts.V4.Permit2`.

  The first `Quoter` and the `SwapRouter` / `SwapRouter02` routers are left out:
  QuoterV2 and the Universal Router supersede them for new integrations.

  Addresses differ per chain: Ethereum, Arbitrum One, OP Mainnet and Polygon
  share the factory, position manager and quoter addresses, Base has its own.
  On every chain here, a pool's address is the factory's CREATE2 address for the
  salt `keccak256(abi.encode(token0, token1, fee))` and the canonical V3 pool
  init code hash,
  `0xe34f199b19b2b4f47f68442619d555527d244f78a3297ea89325f843f87b8b54`.

  Addresses are stored raw and returned EIP-55 checksummed via
  `Ethers.Utils.to_checksum_address/1`. Callers that need other addresses (a
  local fork, a testnet) can layer their own table over this one.
  """

  @typedoc "A V3 contract this table can resolve."
  @type contract ::
          :factory
          | :position_manager
          | :quoter
          | :universal_router
          | :permit2

  @permit2 "0x000000000022d473030f116ddee9f6b43ac78ba3"

  # The factory, position manager and QuoterV2 shared by every chain here but Base.
  @factory "0x1f98431c8ad98523631ae4a59f267346ea31f984"
  @position_manager "0xc36442b4a4522e871399cd717abdd847ab11fe88"
  @quoter "0x61ffe014ba17989e743c5f6cb21bf9697530b21e"

  # chain_id => %{contract => raw address}
  @deployments %{
    # Ethereum Mainnet
    1 => %{
      factory: @factory,
      position_manager: @position_manager,
      quoter: @quoter,
      universal_router: "0x23617e59a5925b2a4bf75d73ff6711cd0b29de85",
      permit2: @permit2
    },
    # Arbitrum One
    42_161 => %{
      factory: @factory,
      position_manager: @position_manager,
      quoter: @quoter,
      universal_router: "0x2d01411773c8c24805306e89a41f7855c3c4fe65",
      permit2: @permit2
    },
    # Base
    8453 => %{
      factory: "0x33128a8fc17869897dce68ed026d694621f6fdfd",
      position_manager: "0x03a520b32c04bf3beef7beb72e919cf822ed34f1",
      quoter: "0x3d4e44eb1374240ce5f1b871ab261cd16335b76a",
      universal_router: "0xd6145b2d3f379919e8cdeda7b97e37c4b2ca9c40",
      permit2: @permit2
    },
    # OP Mainnet
    10 => %{
      factory: @factory,
      position_manager: @position_manager,
      quoter: @quoter,
      universal_router: "0xc09255d86db563cbc11c2fcf4a0c512e160111b4",
      permit2: @permit2
    },
    # Polygon
    137 => %{
      factory: @factory,
      position_manager: @position_manager,
      quoter: @quoter,
      universal_router: "0xdc264714f68d84cf29bc605589405e78bdbe7c9f",
      permit2: @permit2
    }
  }

  @doc """
  Resolves the deployed address of a V3 `contract` on `chain_id`.

  Returns the EIP-55 checksummed address, or `{:error, :not_deployed}` when the
  chain (or the specific contract on that chain) is not in the canonical table.

  ## Examples

      iex> Uniswap.V3.Deployments.address(1, :factory)
      {:ok, "0x1F98431c8aD98523631AE4a59f267346ea31F984"}

      iex> Uniswap.V3.Deployments.address(8453, :quoter)
      {:ok, "0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a"}

      iex> Uniswap.V3.Deployments.address(999, :factory)
      {:error, :not_deployed}
  """
  @spec address(non_neg_integer(), contract()) :: {:ok, String.t()} | {:error, :not_deployed}
  def address(chain_id, contract) do
    with {:ok, chain} <- Map.fetch(@deployments, chain_id),
         {:ok, raw} <- Map.fetch(chain, contract) do
      {:ok, Ethers.Utils.to_checksum_address(raw)}
    else
      :error -> {:error, :not_deployed}
    end
  end

  @doc """
  The list of chain ids present in the canonical deployments table.

  ## Examples

      iex> Enum.sort(Uniswap.V3.Deployments.supported_chain_ids())
      [1, 10, 137, 8453, 42_161]
  """
  @spec supported_chain_ids() :: [non_neg_integer()]
  def supported_chain_ids, do: Map.keys(@deployments)
end
