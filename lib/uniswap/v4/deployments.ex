defmodule Uniswap.V4.Deployments do
  @moduledoc """
  Canonical Uniswap V4 contract deployment addresses, per chain.

  Sourced from Uniswap's official V4 deployments page and its deployments feed,
  captured 2026-12. Every V4 address differs per chain (except Permit2, which is
  the same on every chain).

    * `:quoter` is the `V4Quoter` Uniswap lists today; the first V4 quoter
      deployments are no longer listed.
    * `:universal_router` is Universal Router 2.1.2, the version Uniswap directs
      integrators to. Its swap inputs carry the per-hop `minHopPriceX36` limits
      that `Uniswap.V4.Planner` encodes; Universal Router 2.0 lives at other
      addresses and decodes a different layout.

  Addresses are stored raw and returned EIP-55 checksummed via
  `Ethers.Utils.to_checksum_address/1`.

  Callers that need other addresses (a local fork, a testnet) can layer their
  own table over this one.

  `deploy_block/2` gives the block each contract was deployed at, for bounding
  event-log scans (e.g. posm `Transfer` logs) to the contract's lifetime.
  """

  @typedoc "A V4 contract this table can resolve."
  @type contract ::
          :pool_manager
          | :position_manager
          | :state_view
          | :quoter
          | :universal_router
          | :permit2

  @permit2 "0x000000000022d473030f116ddee9f6b43ac78ba3"

  # chain_id => %{contract => raw address}
  @deployments %{
    # Ethereum Mainnet
    1 => %{
      pool_manager: "0x000000000004444c5dc75cb358380d2e3de08a90",
      position_manager: "0xbd216513d74c8cf14cf4747e6aaa6420ff64ee9e",
      state_view: "0x7ffe42c4a5deea5b0fec41c94c136cf115597227",
      quoter: "0x99bd42b2b22e531f283b7f8a86dff631eb16a9d1",
      universal_router: "0x23617e59a5925b2a4bf75d73ff6711cd0b29de85",
      permit2: @permit2
    },
    # Arbitrum One
    42_161 => %{
      pool_manager: "0x360e68faccca8ca495c1b759fd9eee466db9fb32",
      position_manager: "0xd88f38f930b7952f2db2432cb002e7abbf3dd869",
      state_view: "0x76fd297e2d437cd7f76d50f01afe6160f86e9990",
      quoter: "0x8928074ca1b241d8ec02815881c1af11e8bc5219",
      universal_router: "0x2d01411773c8c24805306e89a41f7855c3c4fe65",
      permit2: @permit2
    },
    # Base
    8453 => %{
      pool_manager: "0x498581ff718922c3f8e6a244956af099b2652b2b",
      position_manager: "0x7c5f5a4bbd8fd63184577525326123b519429bdc",
      state_view: "0xa3c0c9b65bad0b08107aa264b0f3db444b867a71",
      quoter: "0xe1a6c5803e3c44368b171bd680c7d32dfc92ca47",
      universal_router: "0xd6145b2d3f379919e8cdeda7b97e37c4b2ca9c40",
      permit2: @permit2
    },
    # OP Mainnet
    10 => %{
      pool_manager: "0x9a13f98cb987694c9f086b1f5eb990eea8264ec3",
      position_manager: "0x3c3ea4b57a46241e54610e5f022e5c45859a1017",
      state_view: "0xc18a3169788f4f75a170290584eca6395c75ecdb",
      quoter: "0xd673f731edfe5aaf1bda7fd43d13bbb5150b87ca",
      universal_router: "0xc09255d86db563cbc11c2fcf4a0c512e160111b4",
      permit2: @permit2
    },
    # Polygon
    137 => %{
      pool_manager: "0x67366782805870060151383f4bbff9dab53e5cd6",
      position_manager: "0x1ec2ebf4f37e7363fdfe3551602425af0b3ceef9",
      state_view: "0x5ea1bd7974c8a611cbab0bdcafcb1d9cc9b3ba5a",
      quoter: "0x31ab0dea31fc0ad5a54f03cd59c896ecd067447b",
      universal_router: "0xdc264714f68d84cf29bc605589405e78bdbe7c9f",
      permit2: @permit2
    }
  }

  @doc """
  Resolves the deployed address of a V4 `contract` on `chain_id`.

  Returns the EIP-55 checksummed address, or `{:error, :not_deployed}` when the
  chain (or the specific contract on that chain) is not in the canonical table.

  ## Examples

      iex> Uniswap.V4.Deployments.address(1, :pool_manager)
      {:ok, "0x000000000004444c5dc75cB358380D2e3dE08A90"}

      iex> Uniswap.V4.Deployments.address(999, :pool_manager)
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

  # chain_id => %{contract => first block at which the contract has code}.
  #
  # Found by binary-searching `eth_getCode(address, block)` against public archive
  # RPCs (2026-12), then confirming code is absent at N-1 and present at N. A
  # node that prunes old state can answer "0x" instead of an error, so each N-1
  # check also confirmed the node serves that state: Permit2 (deployed long
  # before V4) has code at N-1. Every value was cross-checked on a second
  # provider (drpc, blastapi, meowrpc, mainnet.optimism.io, onfinality), except
  # Polygon, which only drpc could serve.
  @deploy_blocks %{
    1 => %{position_manager: 21_689_089},
    42_161 => %{position_manager: 297_842_893},
    8453 => %{position_manager: 25_350_993},
    10 => %{position_manager: 130_947_681},
    137 => %{position_manager: 66_980_394}
  }

  @doc """
  Resolves the block at which V4 `contract` was deployed on `chain_id`: the first
  block at which its address has code.

  No event of the contract can precede this block, so it is an exact lower bound
  for log scans. Only `:position_manager` is recorded today; any other contract,
  or a chain outside the table, returns `{:error, :not_deployed}`.

  ## Examples

      iex> Uniswap.V4.Deployments.deploy_block(1, :position_manager)
      {:ok, 21_689_089}

      iex> Uniswap.V4.Deployments.deploy_block(999, :position_manager)
      {:error, :not_deployed}
  """
  @spec deploy_block(non_neg_integer(), contract()) ::
          {:ok, non_neg_integer()} | {:error, :not_deployed}
  def deploy_block(chain_id, contract) do
    with {:ok, chain} <- Map.fetch(@deploy_blocks, chain_id),
         {:ok, block} <- Map.fetch(chain, contract) do
      {:ok, block}
    else
      :error -> {:error, :not_deployed}
    end
  end

  @doc """
  The list of chain ids present in the canonical deployments table.
  """
  @spec supported_chain_ids() :: [non_neg_integer()]
  def supported_chain_ids, do: Map.keys(@deployments)
end
