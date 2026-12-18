defmodule Uniswap.Contracts.QuoterV2Test do
  use ExUnit.Case, async: true

  alias Uniswap.Contracts.QuoterV2

  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"

  # Both single-pool params structs: (tokenIn, tokenOut, amount, fee, sqrtPriceLimitX96).
  @single_params_type {:tuple, [:address, :address, {:uint, 256}, {:uint, 24}, {:uint, 160}]}

  defp selector(signature) do
    <<selector::binary-size(4), _::binary>> = ExKeccak.hash_256(signature)
    selector
  end

  defp calldata(%Ethers.TxData{data: data}), do: data

  defp address_bytes(address), do: Ethers.Utils.hex_decode!(address)

  test "quoteExactInputSingle encodes its params struct as one tuple" do
    params = {@weth, @usdc, 10 ** 18, 3_000, 0}
    tx_data = QuoterV2.quote_exact_input_single(params)
    data = calldata(tx_data)

    assert <<selector::binary-size(4), args::binary>> = data

    assert selector ==
             selector("quoteExactInputSingle((address,address,uint256,uint24,uint160))")

    assert [{token_in, token_out, 1_000_000_000_000_000_000, 3_000, 0}] =
             ABI.TypeDecoder.decode_raw(args, [@single_params_type])

    assert token_in == address_bytes(@weth)
    assert token_out == address_bytes(@usdc)
    assert {:ok, ^params} = Ethers.TxData.abi_decode(data, tx_data, :input)
  end

  test "quoteExactOutputSingle encodes its params struct as one tuple" do
    sqrt_price_limit_x96 = 2 ** 96
    params = {@usdc, @weth, 1_000_000, 500, sqrt_price_limit_x96}
    tx_data = QuoterV2.quote_exact_output_single(params)
    data = calldata(tx_data)

    assert <<selector::binary-size(4), args::binary>> = data

    assert selector ==
             selector("quoteExactOutputSingle((address,address,uint256,uint24,uint160))")

    assert [{token_in, token_out, 1_000_000, 500, ^sqrt_price_limit_x96}] =
             ABI.TypeDecoder.decode_raw(args, [@single_params_type])

    assert token_in == address_bytes(@usdc)
    assert token_out == address_bytes(@weth)
    assert {:ok, ^params} = Ethers.TxData.abi_decode(data, tx_data, :input)
  end

  test "defaults to the Ethereum mainnet deployment" do
    assert QuoterV2.__default_address__() == "0x61fFE014bA17989E743c5F6cB21bF9697530B21e"
  end
end
