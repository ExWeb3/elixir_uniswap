defmodule Uniswap.Test.GoldenVectors do
  @moduledoc false
  # Loads the golden vectors that `test/fixtures/solidity` generates from
  # v3-core v1.0.0 and v4-core v4.0.0, and decodes the revert data they record.

  @dir Path.expand("../fixtures/pool", __DIR__)

  # Custom errors of v4-core v4.0.0 that the ported code can raise.
  @v4_errors [
    "CannotUpdateEmptyPosition()",
    "InvalidFeeForExactOut()",
    "InvalidPrice()",
    "InvalidPriceOrLiquidity()",
    "InvalidSqrtPrice(uint160)",
    "LPFeeTooLarge(uint24)",
    "NoLiquidityToReceiveFees()",
    "NotEnoughLiquidity()",
    "PoolAlreadyInitialized()",
    "PoolNotInitialized()",
    "PriceLimitAlreadyExceeded(uint160,uint160)",
    "PriceLimitOutOfBounds(uint160)",
    "PriceOverflow()",
    "ProtocolFeeTooLarge(uint24)",
    "SafeCastOverflow()",
    "SwapAmountCannotBeZero()",
    "TickLiquidityOverflow(int24)",
    "TickLowerOutOfBounds(int24)",
    "TickMisaligned(int24,int24)",
    "TickUpperOutOfBounds(int24)",
    "TicksMisordered(int24,int24)"
  ]

  @selectors Map.new(@v4_errors, fn signature ->
               [name | _] = String.split(signature, "(")
               selector = signature |> ExKeccak.hash_256() |> binary_part(0, 4)
               {selector, name |> Macro.underscore() |> String.to_atom()}
             end)

  @panic_selector <<0x4E, 0x48, 0x7B, 0x71>>
  @error_string_selector <<0x08, 0xC3, 0x79, 0xA0>>

  @doc "Loads a fixture file from `test/fixtures/pool`."
  def load(name), do: @dir |> Path.join(name) |> File.read!() |> JSON.decode!()

  @doc "Parses a decimal-string integer from a fixture."
  def int(value) when is_binary(value), do: String.to_integer(value)

  @doc """
  Decodes recorded revert data:

    * `:unnamed` — a bare `revert()` or `require` without a reason (v3-core,
      FullMath);
    * `{:string, reason}` — `Error(string)`, v3-core's short codes;
    * `{:panic, code}` — a Solidity 0.8 panic;
    * an atom — a v4-core custom error, snake-cased.
  """
  def decode_revert("0x"), do: :unnamed

  def decode_revert("0x" <> hex) do
    case Base.decode16!(hex, case: :mixed) do
      <<@panic_selector, code::256>> ->
        {:panic, code}

      <<@error_string_selector, _offset::256, length::256, reason::binary-size(length),
        _::binary>> ->
        {:string, reason}

      <<selector::binary-size(4), _::binary>> ->
        Map.fetch!(@selectors, selector)
    end
  end

  @doc """
  The atom the port should return for a decoded revert, or `:any` when the
  Solidity reverted without saying why. `overrides` maps decoded reverts whose
  atom depends on the call (`SafeCastOverflow` in `addDelta`, for example).
  """
  def expected_error(err_hex, overrides \\ %{}) do
    decoded = decode_revert(err_hex)

    case Map.fetch(overrides, decoded) do
      {:ok, expected} -> expected
      :error -> default_error(decoded)
    end
  end

  defp default_error(:unnamed), do: :any
  defp default_error({:panic, 0x11}), do: :arithmetic_overflow
  defp default_error({:panic, 0x12}), do: :division_by_zero
  defp default_error({:string, _reason}), do: :any
  defp default_error(atom) when is_atom(atom), do: atom

  @doc "Whether `result` is the revert the fixture recorded."
  def revert_matches?({:error, _reason}, :any), do: true
  def revert_matches?({:error, reason}, reasons) when is_list(reasons), do: reason in reasons
  def revert_matches?({:error, reason}, expected), do: reason == expected
  def revert_matches?(_result, _expected), do: false
end
