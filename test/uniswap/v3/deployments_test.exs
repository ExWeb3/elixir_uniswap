defmodule Uniswap.V3.DeploymentsTest do
  use ExUnit.Case, async: true
  doctest Uniswap.V3.Deployments

  alias Uniswap.Contracts.NonfungiblePositionManager
  alias Uniswap.Contracts.QuoterV2
  alias Uniswap.Contracts.V3Factory
  alias Uniswap.V3.Deployments

  @contracts [:factory, :position_manager, :quoter, :universal_router, :permit2]

  describe "address/2" do
    test "returns checksummed mainnet addresses for every contract" do
      assert {:ok, "0x1F98431c8aD98523631AE4a59f267346ea31F984"} =
               Deployments.address(1, :factory)

      assert {:ok, "0xC36442b4a4522E871399CD717aBDD847Ab11FE88"} =
               Deployments.address(1, :position_manager)

      assert {:ok, "0x61fFE014bA17989E743c5F6cB21bF9697530B21e"} =
               Deployments.address(1, :quoter)

      assert {:ok, "0x23617e59A5925b2A4Bf75d73ff6711cD0b29De85"} =
               Deployments.address(1, :universal_router)

      assert {:ok, "0x000000000022D473030F116dDEE9F6B43aC78BA3"} =
               Deployments.address(1, :permit2)
    end

    test "Base has its own factory, position manager and quoter" do
      assert {:ok, "0x33128a8fC17869897dcE68Ed026d694621f6FDfD"} =
               Deployments.address(8453, :factory)

      assert {:ok, "0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1"} =
               Deployments.address(8453, :position_manager)

      assert {:ok, "0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a"} =
               Deployments.address(8453, :quoter)
    end

    test "resolves every contract on every supported chain to a checksummed address" do
      for chain_id <- Deployments.supported_chain_ids(), contract <- @contracts do
        assert {:ok, address} = Deployments.address(chain_id, contract)
        # Round-trips through the checksum function unchanged => valid EIP-55.
        assert address == Ethers.Utils.to_checksum_address(address)
      end
    end

    test "the Universal Router and Permit2 are the ones in the V4 table" do
      for chain_id <- Deployments.supported_chain_ids(),
          contract <- [:universal_router, :permit2] do
        assert Deployments.address(chain_id, contract) ==
                 Uniswap.V4.Deployments.address(chain_id, contract)
      end
    end

    test "the bindings' default addresses are the Ethereum mainnet deployments" do
      assert {:ok, V3Factory.__default_address__()} == Deployments.address(1, :factory)

      assert {:ok, NonfungiblePositionManager.__default_address__()} ==
               Deployments.address(1, :position_manager)

      assert {:ok, QuoterV2.__default_address__()} == Deployments.address(1, :quoter)
    end

    test "returns :not_deployed for an unknown chain" do
      assert {:error, :not_deployed} = Deployments.address(999, :factory)
    end

    test "returns :not_deployed for an unknown contract on a known chain" do
      assert {:error, :not_deployed} = Deployments.address(1, :nonexistent_contract)
    end
  end

  describe "supported_chain_ids/0" do
    test "covers the same chains as the V4 table" do
      assert Enum.sort(Deployments.supported_chain_ids()) ==
               Enum.sort(Uniswap.V4.Deployments.supported_chain_ids())
    end
  end
end
