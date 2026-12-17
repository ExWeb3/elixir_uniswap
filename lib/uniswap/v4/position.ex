defmodule Uniswap.V4.Position do
  @moduledoc """
  Protocol-pure byte-level codecs for Uniswap V4 positions.

  Two pieces of the V4 position model are pure functions over raw bytes, with no
  dependency on any application type — so they live here alongside the other
  protocol helpers (precedent: `Uniswap.Contracts.V3Pool.position_key/3`):

    * `position_key/4` — the `bytes32` that keys a position inside the core
      `PoolManager` (`Position.calculatePositionKey` in
      `v4-core:src/libraries/Position.sol`). For a PositionManager ("posm")
      position the `owner` is the posm address and the `salt` is
      `<<token_id::256>>`.
    * `decode_position_info/1` — unpacks the posm `PositionInfo` `uint256`
      returned by `PositionManager.getPoolAndPositionInfo`
      (`v4-periphery:src/libraries/PositionInfoLibrary.sol`).

  Unlike Uniswap V3 there is no `tokensOwed` in core position state; fees are
  credited automatically on every `modifyLiquidity`.
  """

  import Bitwise

  @byte_mask 0xFF
  @int24_mask 0xFFFFFF
  @int24_sign_bit 0x800000
  @int24_modulus 0x1000000

  @typedoc """
  The decoded posm `PositionInfo`.

    * `:has_subscriber?` — whether the position has a subscriber (low byte nonzero)
    * `:tick_lower` / `:tick_upper` — the position's tick range (sign-extended int24)
    * `:pool_id_truncated` — the upper 200 bits of the info word; equals the
      truncated pool id used as the posm `poolKeys` mapping key. The **full** pool
      id must be recomputed from the returned `PoolKey`
      (`Uniswap.V4.PoolKey.pool_id/1`); this value is only a lookup key.
  """
  @type position_info :: %{
          has_subscriber?: boolean(),
          tick_lower: integer(),
          tick_upper: integer(),
          pool_id_truncated: non_neg_integer()
        }

  @doc """
  Computes a V4 core position key as a 32-byte binary:
  `keccak256(owner(20) ‖ tickLower(int24) ‖ tickUpper(int24) ‖ salt(32))`.

  The preimage is **packed** (58 bytes) — the ticks are 3-byte two's-complement
  big-endian, not ABI-padded words. `owner` is a hex-address string; `salt` is a
  32-byte binary (for posm positions, `<<token_id::256>>` — see
  `token_id_salt/1`).
  """
  @spec position_key(String.t(), integer(), integer(), binary()) :: binary()
  def position_key(owner, tick_lower, tick_upper, salt)
      when is_binary(salt) and byte_size(salt) == 32 do
    owner_bytes = Ethers.Utils.hex_decode!(owner)

    <<owner_bytes::binary-size(20), tick_lower::signed-24, tick_upper::signed-24,
      salt::binary-size(32)>>
    |> ExKeccak.hash_256()
  end

  @doc """
  The 32-byte salt for a posm position: `<<token_id::256>>`.
  """
  @spec token_id_salt(non_neg_integer()) :: <<_::256>>
  def token_id_salt(token_id) when is_integer(token_id) and token_id >= 0 do
    <<token_id::unsigned-256>>
  end

  @doc """
  Unpacks a posm `PositionInfo` `uint256` into its fields.

  Bit layout (low → high): `hasSubscriber(8) ‖ tickLower(24) ‖ tickUpper(24) ‖
  poolId(200)`.
  """
  @spec decode_position_info(non_neg_integer()) :: position_info()
  def decode_position_info(info) when is_integer(info) and info >= 0 do
    %{
      has_subscriber?: (info &&& @byte_mask) != 0,
      tick_lower: sign_extend_24(info >>> 8),
      tick_upper: sign_extend_24(info >>> 32),
      pool_id_truncated: info >>> 56
    }
  end

  defp sign_extend_24(value) do
    masked = value &&& @int24_mask

    if (masked &&& @int24_sign_bit) != 0 do
      masked - @int24_modulus
    else
      masked
    end
  end
end
