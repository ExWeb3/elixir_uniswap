defmodule Uniswap.V4.DeploymentsTest do
  use ExUnit.Case
  doctest Uniswap.V4.Deployments

  alias Uniswap.V4.Deployments

  describe "address/2" do
    test "returns checksummed mainnet addresses for every contract" do
      assert {:ok, "0x000000000004444c5dc75cB358380D2e3dE08A90"} =
               Deployments.address(1, :pool_manager)

      assert {:ok, "0xbD216513d74C8cf14cf4747E6AaA6420FF64ee9e"} =
               Deployments.address(1, :position_manager)

      assert {:ok, "0x7fFE42C4a5DEeA5b0feC41C94C136Cf115597227"} =
               Deployments.address(1, :state_view)

      assert {:ok, "0x99bd42B2B22e531f283b7F8a86dFf631EB16A9D1"} =
               Deployments.address(1, :quoter)

      assert {:ok, "0x23617e59A5925b2A4Bf75d73ff6711cD0b29De85"} =
               Deployments.address(1, :universal_router)

      assert {:ok, "0x000000000022D473030F116dDEE9F6B43aC78BA3"} =
               Deployments.address(1, :permit2)
    end

    test "the bindings' default addresses are the Ethereum mainnet deployments" do
      bindings = [
        pool_manager: Uniswap.Contracts.V4.PoolManager,
        position_manager: Uniswap.Contracts.V4.PositionManager,
        state_view: Uniswap.Contracts.V4.StateView,
        quoter: Uniswap.Contracts.V4.Quoter,
        universal_router: Uniswap.Contracts.V4.UniversalRouter,
        permit2: Uniswap.Contracts.V4.Permit2
      ]

      for {contract, binding} <- bindings do
        assert {:ok, binding.__default_address__()} == Deployments.address(1, contract)
      end
    end

    test "Permit2 is the same address on every supported chain" do
      permit2 = "0x000000000022D473030F116dDEE9F6B43aC78BA3"

      for chain_id <- Deployments.supported_chain_ids() do
        assert {:ok, ^permit2} = Deployments.address(chain_id, :permit2)
      end
    end

    test "resolves every contract on every supported chain to a checksummed address" do
      contracts = [
        :pool_manager,
        :position_manager,
        :state_view,
        :quoter,
        :universal_router,
        :permit2
      ]

      for chain_id <- Deployments.supported_chain_ids(), contract <- contracts do
        assert {:ok, address} = Deployments.address(chain_id, contract)
        # Round-trips through the checksum function unchanged => valid EIP-55.
        assert address == Ethers.Utils.to_checksum_address(address)
      end
    end

    test "returns :not_deployed for an unknown chain" do
      assert {:error, :not_deployed} = Deployments.address(999, :pool_manager)
    end

    test "returns :not_deployed for an unknown contract on a known chain" do
      assert {:error, :not_deployed} = Deployments.address(1, :nonexistent_contract)
    end
  end

  describe "deploy_block/2" do
    test "returns the verified posm deploy block for every supported chain" do
      assert {:ok, 21_689_089} = Deployments.deploy_block(1, :position_manager)
      assert {:ok, 297_842_893} = Deployments.deploy_block(42_161, :position_manager)
      assert {:ok, 25_350_993} = Deployments.deploy_block(8453, :position_manager)
      assert {:ok, 130_947_681} = Deployments.deploy_block(10, :position_manager)
      assert {:ok, 66_980_394} = Deployments.deploy_block(137, :position_manager)
    end

    test "covers the posm on every chain in the address table" do
      for chain_id <- Deployments.supported_chain_ids() do
        assert {:ok, block} = Deployments.deploy_block(chain_id, :position_manager)
        assert is_integer(block) and block > 0
      end
    end

    test "returns :not_deployed for an unknown chain" do
      assert {:error, :not_deployed} = Deployments.deploy_block(999, :position_manager)
    end

    test "returns :not_deployed for a contract without a recorded block" do
      assert {:error, :not_deployed} = Deployments.deploy_block(1, :pool_manager)
    end
  end

  describe "supported_chain_ids/0" do
    test "includes the mainnet and the major L2s" do
      ids = Deployments.supported_chain_ids()
      assert 1 in ids
      assert 42_161 in ids
      assert 8453 in ids
      assert 10 in ids
      assert 137 in ids
    end
  end
end
