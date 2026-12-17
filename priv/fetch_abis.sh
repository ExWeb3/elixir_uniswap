#!/bin/bash -e

echo "Installing deps with yarn"
yarn install


# move contract abi files out of node_modules
mkdir -p abis/v3-core
cp -r node_modules/@uniswap/v3-core/artifacts/contracts/* abis/v3-core/

mkdir -p abis/v3-periphery
cp -r node_modules/@uniswap/v3-periphery/artifacts/contracts/* abis/v3-periphery/

# Uniswap V4 ships Foundry artifacts (an object with an "abi" array, which
# Ethers.Contract consumes just like the Hardhat V3 artifacts). v4-core places
# them under `out/`, v4-periphery under `foundry-out/`. Only the contracts this
# library binds are copied, to keep priv/abis small.
mkdir -p abis/v4-core/PoolManager.sol
cp node_modules/@uniswap/v4-core/out/PoolManager.sol/PoolManager.json abis/v4-core/PoolManager.sol/

mkdir -p abis/v4-periphery/StateView.sol
mkdir -p abis/v4-periphery/PositionManager.sol
mkdir -p abis/v4-periphery/V4Quoter.sol
cp node_modules/@uniswap/v4-periphery/foundry-out/StateView.sol/StateView.json abis/v4-periphery/StateView.sol/
cp node_modules/@uniswap/v4-periphery/foundry-out/PositionManager.sol/PositionManager.json abis/v4-periphery/PositionManager.sol/
cp node_modules/@uniswap/v4-periphery/foundry-out/V4Quoter.sol/V4Quoter.json abis/v4-periphery/V4Quoter.sol/

# NOTE: abis/permit2/IAllowanceTransfer.json and
# abis/universal-router/UniversalRouter.json are hand-written minimal ABIs
# (those contracts live in separate repos and are not fetched here). Do not
# overwrite them from node_modules.

echo "Contract ABIs refreshed!"
