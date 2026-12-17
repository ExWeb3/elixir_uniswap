defmodule Uniswap.V4.PositionTest do
  use ExUnit.Case

  import Bitwise

  alias Uniswap.V4.Position

  @posm "0x000000000004444c5dc75cB358380D2e3dE08A90"

  describe "position_key/4" do
    test "matches the packed keccak256 of owner ‖ tickLower ‖ tickUpper ‖ salt" do
      salt = Position.token_id_salt(123)

      # Pinned golden vector (regression guard).
      assert Ethers.Utils.hex_encode(Position.position_key(@posm, -276_330, -276_320, salt)) ==
               "0xf34bf27f5c053981356dfbe74043a428350f0b8d67264c5c2ef52fd1821af590"
    end

    test "the preimage is exactly 58 packed bytes (independent construction)" do
      salt = Position.token_id_salt(123)
      owner_bytes = Ethers.Utils.hex_decode!(@posm)

      preimage = owner_bytes <> <<-276_330::signed-24>> <> <<-276_320::signed-24>> <> salt
      assert byte_size(preimage) == 58

      # Hashing the independently-built preimage must reproduce position_key/4,
      # proving field order, int24 packing, and sign handling.
      assert ExKeccak.hash_256(preimage) == Position.position_key(@posm, -276_330, -276_320, salt)
    end

    test "produces a 32-byte binary and is deterministic" do
      salt = Position.token_id_salt(1)
      key = Position.position_key(@posm, -100, 100, salt)
      assert byte_size(key) == 32
      assert key == Position.position_key(@posm, -100, 100, salt)
    end

    test "distinct ticks or salts yield distinct keys" do
      s1 = Position.token_id_salt(1)
      s2 = Position.token_id_salt(2)

      assert Position.position_key(@posm, -100, 100, s1) !=
               Position.position_key(@posm, -100, 100, s2)

      assert Position.position_key(@posm, -100, 100, s1) !=
               Position.position_key(@posm, -200, 100, s1)
    end
  end

  describe "token_id_salt/1" do
    test "encodes the token id as a 32-byte big-endian word" do
      assert Position.token_id_salt(1) == <<1::unsigned-256>>
      assert byte_size(Position.token_id_salt(0)) == 32
    end
  end

  describe "decode_position_info/1" do
    test "unpacks subscriber flag, ticks, and truncated pool id" do
      info =
        bor(
          bor(bor(bsl(77, 56), bsl(0xFFFFFF, 32)), bsl(0x000001, 8)),
          1
        )

      assert %{
               has_subscriber?: true,
               tick_lower: 1,
               tick_upper: -1,
               pool_id_truncated: 77
             } = Position.decode_position_info(info)
    end

    test "round-trips positive and negative ticks" do
      # tickLower = -276330, tickUpper = 276330, no subscriber
      lower = -276_330 &&& 0xFFFFFF
      upper = 276_330 &&& 0xFFFFFF
      info = bor(bsl(upper, 32), bsl(lower, 8))

      assert %{
               has_subscriber?: false,
               tick_lower: -276_330,
               tick_upper: 276_330,
               pool_id_truncated: 0
             } = Position.decode_position_info(info)
    end

    test "has_subscriber? is false only when the low byte is zero" do
      assert %{has_subscriber?: false} = Position.decode_position_info(0)
      assert %{has_subscriber?: true} = Position.decode_position_info(0xFF)
      assert %{has_subscriber?: true} = Position.decode_position_info(1)
    end
  end
end
