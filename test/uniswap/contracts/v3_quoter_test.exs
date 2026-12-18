defmodule Uniswap.Contracts.V3QuoterTest do
  use ExUnit.Case, async: true

  alias Uniswap.Contracts.V3Quoter

  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"

  defp selector(signature) do
    <<selector::binary-size(4), _::binary>> = ExKeccak.hash_256(signature)
    selector
  end

  defp calldata(%Ethers.TxData{data: data}), do: data

  test "quoteExactInputSingle encodes the single-pool exact-input quote" do
    tx_data = V3Quoter.quote_exact_input_single(@weth, @usdc, 3_000, 10 ** 18, 0)

    assert <<selector::binary-size(4), args::binary>> = calldata(tx_data)
    assert selector == selector("quoteExactInputSingle(address,address,uint24,uint256,uint160)")
    assert byte_size(args) == 5 * 32
  end

  test "quoteExactOutputSingle encodes the single-pool exact-output quote" do
    tx_data = V3Quoter.quote_exact_output_single(@weth, @usdc, 3_000, 1_000_000, 0)

    assert <<selector::binary-size(4), _args::binary>> = calldata(tx_data)
    assert selector == selector("quoteExactOutputSingle(address,address,uint24,uint256,uint160)")
  end

  test "defaults to the canonical deployment" do
    assert V3Quoter.__default_address__() == "0xb27308f9F90D607463bb33eA1BeBb41C27CE5AB6"
  end
end
