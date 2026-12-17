defmodule Uniswap.V4.Planner do
  @moduledoc """
  Builds the command blobs that drive the Uniswap V4 PositionManager ("posm") and
  the Universal Router.

  Both write paths are *command-driven*: an operation is expressed as a packed
  string of one-byte **action codes** plus a list of **abi-encoded params**, one
  per action. The posm entry point is
  `modifyLiquidities(bytes unlockData, uint256 deadline)` where
  `unlockData = abi.encode(actions, params)`; the Universal Router wraps the very
  same `abi.encode(actions, params)` blob as the single input to its `V4_SWAP`
  command.

  This module is protocol-pure: every function returns raw
  `{actions :: binary(), params :: [binary()]}` (or the finished encodings),
  built only from the action-byte constants in
  `v4-periphery:src/libraries/Actions.sol` and `ABI.TypeEncoder`. It holds no
  addresses and performs no RPC — the app supplies the pool key, currencies, and
  amounts, and turns the returned blobs into contract calls against the per-chain
  posm / Universal Router.

  Addresses are accepted as hex strings (e.g. `"0xA0b8…"`) and abi-encoded as
  20-byte words; `hookData` is always empty (`""`) — this integration targets
  hookless / static-fee pools.
  """

  # --- Action codes (v4-periphery:src/libraries/Actions.sol) ---------------

  @increase_liquidity 0x00
  @decrease_liquidity 0x01
  @mint_position 0x02
  @burn_position 0x03
  @swap_exact_in_single 0x06
  @swap_exact_out_single 0x08
  @settle_all 0x0C
  @settle_pair 0x0D
  @take 0x0E
  @take_all 0x0F
  @take_pair 0x11
  @close_currency 0x12
  @sweep 0x14

  # ActionConstants.MSG_SENDER — the sentinel recipient that resolves to the
  # transaction's `msg.sender` (used to refund overpaid native ETH via SWEEP).
  # The Universal Router's `Dispatcher.map/1` resolves the same sentinel.
  @msg_sender "0x0000000000000000000000000000000000000001"
  @native_currency "0x0000000000000000000000000000000000000000"

  # ActionConstants.OPEN_DELTA — a `TAKE` amount of 0 takes the full open credit.
  @open_delta 0

  # Universal Router command bytes (universal-router@2.0.0
  # `contracts/libraries/Commands.sol`, the release deployed as
  # `UniversalRouterV2`). The router uses the low 6 bits of a command byte for
  # the command id.
  @v4_swap_command 0x10
  @ur_sweep_command 0x04

  # Universal Router `Constants.ETH` — the SWEEP token sentinel for native ETH.
  @ur_eth "0x0000000000000000000000000000000000000000"

  @empty_hook_data ""

  # --- ABI type fragments ---------------------------------------------------

  # Solidity `PoolKey {Currency currency0; Currency currency1; uint24 fee;
  # int24 tickSpacing; IHooks hooks;}` — Currency/IHooks are addresses.
  @pool_key_type {:tuple, [:address, :address, {:uint, 24}, {:int, 24}, :address]}

  @typedoc "A built plan: the packed action bytes and the per-action abi params."
  @type plan :: {actions :: binary(), params :: [binary(), ...]}

  @typedoc """
  Options for the single-hop swap planners.

    * `:recipient` — hex address to pay the swap output to. When omitted, the
      output goes to the transaction's `msg.sender` via `TAKE_ALL`.
  """
  @type swap_opts :: [recipient: String.t()]

  @typedoc """
  Options for `universal_router_execute/3`.

    * `:refund_native` — when `true`, appends a Universal Router `SWEEP` of
      native ETH to `msg.sender` after `V4_SWAP`. Set it whenever the swap input
      is native ETH paid via `msg.value`. Defaults to `false`.
  """
  @type execute_opts :: [refund_native: boolean()]

  # === Liquidity actions ====================================================

  @doc """
  Plans a `MINT_POSITION` followed by `SETTLE_PAIR`.

  Mints a new position with the given `liquidity` in `[tick_lower, tick_upper]`,
  capping the tokens pulled from the payer at `amount_0_max` / `amount_1_max`
  (V4 mint enforces *maximums*, not minimums), and settles both currencies from
  the payer.
  """
  @spec mint(
          Uniswap.V4.PoolKey.t(),
          integer(),
          integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          String.t()
        ) :: plan()
  def mint(pool_key, tick_lower, tick_upper, liquidity, amount_0_max, amount_1_max, owner) do
    mint_params =
      encode(
        [
          @pool_key_type,
          {:int, 24},
          {:int, 24},
          {:uint, 256},
          {:uint, 128},
          {:uint, 128},
          :address,
          :bytes
        ],
        [
          pool_key_data(pool_key),
          tick_lower,
          tick_upper,
          liquidity,
          amount_0_max,
          amount_1_max,
          addr(owner),
          @empty_hook_data
        ]
      )

    settle_params = settle_pair_params(pool_key.currency_0, pool_key.currency_1)

    {[@mint_position, @settle_pair], [mint_params, settle_params]}
    |> maybe_native_sweep(pool_key.currency_0)
    |> finish()
  end

  @doc """
  Plans an `INCREASE_LIQUIDITY` followed by two `CLOSE_CURRENCY` actions.

  `CLOSE_CURRENCY` per currency is used (rather than `SETTLE_PAIR`) so the plan
  stays correct even when auto-credited fees flip one side from a debt to a
  credit — `CLOSE_CURRENCY` settles or takes as needed.
  """
  @spec increase(
          String.t(),
          String.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) :: plan()
  def increase(currency_0, currency_1, token_id, liquidity, amount_0_max, amount_1_max) do
    incr_params =
      encode(
        [{:uint, 256}, {:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes],
        [token_id, liquidity, amount_0_max, amount_1_max, @empty_hook_data]
      )

    {[@increase_liquidity, @close_currency, @close_currency],
     [incr_params, close_currency_params(currency_0), close_currency_params(currency_1)]}
    |> maybe_native_sweep(currency_0)
    |> finish()
  end

  @doc """
  Plans a `DECREASE_LIQUIDITY` followed by `TAKE_PAIR` (paying both currencies to
  `recipient`).
  """
  @spec decrease(
          String.t(),
          String.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          String.t()
        ) :: plan()
  def decrease(
        currency_0,
        currency_1,
        token_id,
        liquidity,
        amount_0_min,
        amount_1_min,
        recipient
      ) do
    decr_params =
      encode(
        [{:uint, 256}, {:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes],
        [token_id, liquidity, amount_0_min, amount_1_min, @empty_hook_data]
      )

    {pack([@decrease_liquidity, @take_pair]),
     [decr_params, take_pair_params(currency_0, currency_1, recipient)]}
  end

  @doc """
  Plans a fee collection: a `DECREASE_LIQUIDITY` with `liquidity = 0` and zero
  minimums (a "poke"), paying the auto-credited fees to `recipient` via
  `TAKE_PAIR`.
  """
  @spec collect(String.t(), String.t(), non_neg_integer(), String.t()) :: plan()
  def collect(currency_0, currency_1, token_id, recipient) do
    decrease(currency_0, currency_1, token_id, 0, 0, 0, recipient)
  end

  @doc """
  Plans a `BURN_POSITION` followed by `TAKE_PAIR`.
  """
  @spec burn(
          String.t(),
          String.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          String.t()
        ) :: plan()
  def burn(currency_0, currency_1, token_id, amount_0_min, amount_1_min, recipient) do
    burn_params =
      encode(
        [{:uint, 256}, {:uint, 128}, {:uint, 128}, :bytes],
        [token_id, amount_0_min, amount_1_min, @empty_hook_data]
      )

    {pack([@burn_position, @take_pair]),
     [burn_params, take_pair_params(currency_0, currency_1, recipient)]}
  end

  # === Swap actions =========================================================

  @doc """
  Plans an exact-input single-hop swap: `SWAP_EXACT_IN_SINGLE`, `SETTLE_ALL`
  (input), then a take of the output.

  `zero_for_one` selects the direction (`true` = `currency_0` → `currency_1`).
  The input currency is settled up to `amount_in`; the output currency must
  yield at least `amount_out_min`.

  The output take depends on `opts` (see `t:swap_opts/0`):

    * no `:recipient` — `TAKE_ALL(output, amount_out_min)` pays `msg.sender`;
    * `recipient: address` — `TAKE(output, recipient, OPEN_DELTA)` pays the
      full output to `recipient`. The minimum is still enforced:
      `V4Router._swapExactInputSingle` reverts with `V4TooLittleReceived` when
      the swap yields less than `amount_out_min`.
  """
  @spec swap_exact_in_single(
          Uniswap.V4.PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer()
        ) :: plan()
  @spec swap_exact_in_single(
          Uniswap.V4.PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer(),
          swap_opts()
        ) :: plan()
  def swap_exact_in_single(pool_key, zero_for_one, amount_in, amount_out_min, opts \\ []) do
    {input_currency, output_currency} = swap_currencies(pool_key, zero_for_one)

    swap_params =
      encode(
        [{:tuple, [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, :bytes]}],
        [{pool_key_data(pool_key), zero_for_one, amount_in, amount_out_min, @empty_hook_data}]
      )

    {take_code, take_param} =
      case Keyword.get(opts, :recipient) do
        nil -> {@take_all, take_all_params(output_currency, amount_out_min)}
        recipient -> {@take, take_params(output_currency, recipient, @open_delta)}
      end

    {pack([@swap_exact_in_single, @settle_all, take_code]),
     [swap_params, settle_all_params(input_currency, amount_in), take_param]}
  end

  @doc """
  Plans an exact-output single-hop swap: `SWAP_EXACT_OUT_SINGLE`, `SETTLE_ALL`
  (input), then a take of the output.

  `zero_for_one` selects the direction. At most `amount_in_max` of the input
  currency is settled; exactly `amount_out` of the output currency is taken.

  The output take depends on `opts` (see `t:swap_opts/0`):

    * no `:recipient` — `TAKE_ALL(output, amount_out)` pays `msg.sender`;
    * `recipient: address` — `TAKE(output, recipient, amount_out)` pays
      `recipient`. The explicit amount (not `OPEN_DELTA`) keeps the
      exact-output guarantee: a partial fill leaves an unpaid debt and the
      unlock reverts, as `TAKE_ALL`'s minimum would.
  """
  @spec swap_exact_out_single(
          Uniswap.V4.PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer()
        ) :: plan()
  @spec swap_exact_out_single(
          Uniswap.V4.PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer(),
          swap_opts()
        ) :: plan()
  def swap_exact_out_single(pool_key, zero_for_one, amount_out, amount_in_max, opts \\ []) do
    {input_currency, output_currency} = swap_currencies(pool_key, zero_for_one)

    swap_params =
      encode(
        [{:tuple, [@pool_key_type, :bool, {:uint, 128}, {:uint, 128}, :bytes]}],
        [{pool_key_data(pool_key), zero_for_one, amount_out, amount_in_max, @empty_hook_data}]
      )

    {take_code, take_param} =
      case Keyword.get(opts, :recipient) do
        nil -> {@take_all, take_all_params(output_currency, amount_out)}
        recipient -> {@take, take_params(output_currency, recipient, amount_out)}
      end

    {pack([@swap_exact_out_single, @settle_all, take_code]),
     [swap_params, settle_all_params(input_currency, amount_in_max), take_param]}
  end

  # === Finishers ============================================================

  @doc """
  Encodes a plan into the `unlockData` bytes expected by
  `PositionManager.modifyLiquidities/2` and by the Universal Router's `V4_SWAP`
  command input: `abi.encode(bytes actions, bytes[] params)`.
  """
  @spec encode_unlock_data(plan()) :: binary()
  def encode_unlock_data({actions, params})
      when is_binary(actions) and is_list(params) do
    encode([:bytes, {:array, :bytes}], [actions, params])
  end

  @doc """
  The Universal Router command byte for a V4 swap (`V4_SWAP = 0x10`), as a
  1-byte binary suitable for the `commands` argument of `execute/2,3`.
  """
  @spec v4_swap_command() :: <<_::8>>
  def v4_swap_command, do: <<@v4_swap_command>>

  @doc """
  Builds the Universal Router `execute(commands, inputs, deadline)` arguments for
  submitting a single swap `plan`:
  `{<<0x10>>, [encode_unlock_data(plan)], deadline}`.

  With `refund_native: true` (see `t:execute_opts/0`) a `SWEEP` command
  (`0x04`) follows `V4_SWAP`:
  `{<<0x10, 0x04>>, [encode_unlock_data(plan), sweep_input], deadline}`, where
  `sweep_input = abi.encode(address(0), MSG_SENDER, 0)`, i.e. send the router's
  whole native-ETH balance back to `msg.sender`. Pass it when the swap input is
  native ETH: the caller sends `msg.value` up to the input maximum, but
  `SETTLE_ALL` pays only the actual input, so without the sweep the rest stays in
  the router for anyone to take. For an exact-input swap it sweeps 0, which is
  harmless.

  Returns the argument 3-tuple; the caller passes it to the
  `Uniswap.Contracts.V4.UniversalRouter.execute/3` binding with an explicit
  per-chain `to:` address.
  """
  @spec universal_router_execute(plan(), non_neg_integer()) ::
          {binary(), [binary(), ...], non_neg_integer()}
  @spec universal_router_execute(plan(), non_neg_integer(), execute_opts()) ::
          {binary(), [binary(), ...], non_neg_integer()}
  def universal_router_execute(plan, deadline, opts \\ []) do
    swap = {@v4_swap_command, encode_unlock_data(plan)}

    commands =
      if Keyword.get(opts, :refund_native, false) do
        [swap, {@ur_sweep_command, ur_sweep_input(@ur_eth, @msg_sender, 0)}]
      else
        [swap]
      end

    {pack(Enum.map(commands, &elem(&1, 0))), Enum.map(commands, &elem(&1, 1)), deadline}
  end

  # === Helpers ==============================================================

  defp swap_currencies(pool_key, true), do: {pool_key.currency_0, pool_key.currency_1}
  defp swap_currencies(pool_key, false), do: {pool_key.currency_1, pool_key.currency_0}

  # Native ETH always sorts as `currency_0`. When a liquidity op involves it, the
  # payer overpays via `msg.value` (mint/increase settle up to a maximum), so a
  # trailing `SWEEP` refunds the leftover native to `msg.sender`.
  defp maybe_native_sweep({codes, params}, currency) do
    if Uniswap.V4.PoolKey.native_currency?(currency) do
      {codes ++ [@sweep], params ++ [sweep_params(@native_currency, @msg_sender)]}
    else
      {codes, params}
    end
  end

  defp finish({codes, params}), do: {pack(codes), params}

  defp sweep_params(currency, recipient) do
    encode([:address, :address], [addr(currency), addr(recipient)])
  end

  defp settle_pair_params(currency_0, currency_1) do
    encode([:address, :address], [addr(currency_0), addr(currency_1)])
  end

  defp take_pair_params(currency_0, currency_1, recipient) do
    encode(
      [:address, :address, :address],
      [addr(currency_0), addr(currency_1), addr(recipient)]
    )
  end

  defp close_currency_params(currency) do
    encode([:address], [addr(currency)])
  end

  defp settle_all_params(currency, max_amount) do
    encode([:address, {:uint, 256}], [addr(currency), max_amount])
  end

  defp take_all_params(currency, min_amount) do
    encode([:address, {:uint, 256}], [addr(currency), min_amount])
  end

  # `TAKE` params: `(Currency currency, address recipient, uint256 amount)`.
  defp take_params(currency, recipient, amount) do
    encode([:address, :address, {:uint, 256}], [addr(currency), addr(recipient), amount])
  end

  # Universal Router `SWEEP` input: `abi.encode(address token, address recipient,
  # uint256 amountMin)` (Dispatcher reads the three words in that order).
  defp ur_sweep_input(token, recipient, amount_min) do
    encode([:address, :address, {:uint, 256}], [addr(token), addr(recipient), amount_min])
  end

  defp pool_key_data(pool_key) do
    {addr(pool_key.currency_0), addr(pool_key.currency_1), pool_key.fee, pool_key.tick_spacing,
     addr(pool_key.hooks)}
  end

  defp encode(types, data), do: ABI.TypeEncoder.encode(data, types)

  defp addr(hex) when is_binary(hex), do: Ethers.Utils.hex_decode!(hex)

  # Packs a list of action codes into their concatenated byte string. Routed
  # through this `binary()`-returning helper so callers see a generic `binary()`
  # for `actions` rather than a fixed-size `<<_::N>>` (keeps the shared `plan()`
  # spec free of underspec warnings).
  @spec pack([byte()]) :: binary()
  defp pack(codes), do: for(code <- codes, into: <<>>, do: <<code::8>>)
end
