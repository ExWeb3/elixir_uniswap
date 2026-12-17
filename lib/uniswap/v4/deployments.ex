defmodule Uniswap.V4.Deployments do
  @moduledoc """
  Canonical Uniswap V4 contract deployment addresses, per chain.

  Sourced from the official deployments page
  (https://developers.uniswap.org/contracts/v4/deployments), captured 2026-07.
  Every V4 address differs per chain (except Permit2, which is the same on every
  chain).

  Addresses are stored raw and returned EIP-55 checksummed via
  `Ethers.Utils.to_checksum_address/1`.

  Consumers that need to override addresses (anvil forks, testnets) should layer
  their own per-chain registry on top and fall back to this table — see
  `UniLpManager.EvmOperator.contract_address/2`.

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
      quoter: "0x52f0e24d1c21c8a0cb1e5a5dd6198556bd9e1203",
      universal_router: "0x66a9893cc07d91d95644aedd05d03f95e1dba8af",
      permit2: @permit2
    },
    # Arbitrum One
    42_161 => %{
      pool_manager: "0x360e68faccca8ca495c1b759fd9eee466db9fb32",
      position_manager: "0xd88f38f930b7952f2db2432cb002e7abbf3dd869",
      state_view: "0x76fd297e2d437cd7f76d50f01afe6160f86e9990",
      quoter: "0x3972c00f7ed4885e145823eb7c655375d275a1c5",
      universal_router: "0xa51afafe0263b40edaef0df8781ea9aa03e381a3",
      permit2: @permit2
    },
    # Base
    8453 => %{
      pool_manager: "0x498581ff718922c3f8e6a244956af099b2652b2b",
      position_manager: "0x7c5f5a4bbd8fd63184577525326123b519429bdc",
      state_view: "0xa3c0c9b65bad0b08107aa264b0f3db444b867a71",
      quoter: "0x0d5e0f971ed27fbff6c2837bf31316121532048d",
      universal_router: "0x6ff5693b99212da76ad316178a184ab56d299b43",
      permit2: @permit2
    },
    # OP Mainnet
    10 => %{
      pool_manager: "0x9a13f98cb987694c9f086b1f5eb990eea8264ec3",
      position_manager: "0x3c3ea4b57a46241e54610e5f022e5c45859a1017",
      state_view: "0xc18a3169788f4f75a170290584eca6395c75ecdb",
      quoter: "0x1f3131a13296fb91c90870043742c3cdbff1a8d7",
      universal_router: "0x851116d9223fabed8e56c0e6b8ad0c31d98b3507",
      permit2: @permit2
    },
    # Polygon
    137 => %{
      pool_manager: "0x67366782805870060151383f4bbff9dab53e5cd6",
      position_manager: "0x1ec2ebf4f37e7363fdfe3551602425af0b3ceef9",
      state_view: "0x5ea1bd7974c8a611cbab0bdcafcb1d9cc9b3ba5a",
      quoter: "0xb3d5c3dfc3a7aebff71895a7191796bffc2c81b9",
      universal_router: "0x1095692a6237d83c6a72f3f5efedb9a670c49223",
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
