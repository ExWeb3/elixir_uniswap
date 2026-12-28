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

  The router inputs follow Universal Router 2.1.2 (universal-router `2.1.2`, which
  pins v4-periphery `545a5d2`): the V4 swap params and the V3 swap commands
  (`v3_swap_exact_in/4`, `v3_swap_exact_out/4`) carry per-hop `minHopPriceX36`
  limits. A hop's price is its output amount times 10^36 divided by its input
  amount, in raw token units; the swap reverts when a hop's price is below its
  limit. A limit of `0` (V4 single-hop) or an empty list (V3) checks nothing.
  Universal Router 2.0 decodes a different layout: do not send these inputs to
  it.

  This module is protocol-pure: every function returns a raw plan
  `{actions :: binary(), params :: [binary()]}`, a router command
  `{command_byte, input}` or a finished encoding, built only from the
  action-byte and command-byte constants (v4-periphery
  `src/libraries/Actions.sol`, universal-router `contracts/libraries/Commands.sol`)
  and `ABI.TypeEncoder`. It holds no addresses and performs no RPC — the caller
  supplies the pool key, path, currencies and amounts, and turns the returned
  blobs into contract calls against the per-chain posm / Universal Router.

  Addresses are accepted as hex strings (e.g. `"0xA0b8…"`) and abi-encoded as
  20-byte words; `hookData` is always empty (`""`) — this integration targets
  hookless / static-fee pools.
  """

  alias Uniswap.V4.PoolKey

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

  # ActionConstants.ADDRESS_THIS — the sentinel recipient that the Universal
  # Router's `Dispatcher.map/1` resolves to the router itself.
  @address_this "0x0000000000000000000000000000000000000002"

  # ActionConstants.OPEN_DELTA — a `TAKE` amount of 0 takes the full open credit.
  @open_delta 0

  # Universal Router command bytes (universal-router 2.1.2
  # `contracts/libraries/Commands.sol`). The router uses the low 7 bits of a
  # command byte for the command id; the high bit allows the command to revert.
  @v3_swap_exact_in_command 0x00
  @v3_swap_exact_out_command 0x01
  @ur_sweep_command 0x04
  @wrap_eth_command 0x0B
  @unwrap_weth_command 0x0C
  @v4_swap_command 0x10

  # `minHopPriceX36` values that check nothing: `0` for a V4 single-hop swap,
  # an empty array for a V3 swap.
  @no_min_hop_price 0
  @no_min_hop_prices []

  # A V3 path is `token (20 bytes) | fee (3 bytes) | token | ...`.
  @v3_fee_bits 24

  # Universal Router `Constants.ETH` — the SWEEP token sentinel for native ETH.
  @ur_eth "0x0000000000000000000000000000000000000000"

  @empty_hook_data ""

  # --- ABI type fragments ---------------------------------------------------

  # Solidity `PoolKey {Currency currency0; Currency currency1; uint24 fee;
  # int24 tickSpacing; IHooks hooks;}` — Currency/IHooks are addresses.
  @pool_key_type {:tuple, [:address, :address, {:uint, 24}, {:int, 24}, :address]}

  # IV4Router `ExactInputSingleParams {PoolKey poolKey; bool zeroForOne;
  # uint128 amountIn; uint128 amountOutMinimum; uint256 minHopPriceX36;
  # bytes hookData;}` and `ExactOutputSingleParams`, which has the same shape
  # (`amountOut`, `amountInMaximum`).
  @swap_single_params_type {:tuple,
                            [
                              @pool_key_type,
                              :bool,
                              {:uint, 128},
                              {:uint, 128},
                              {:uint, 256},
                              :bytes
                            ]}

  # `V3_SWAP_EXACT_IN` / `V3_SWAP_EXACT_OUT` input: `(address recipient,
  # uint256 amount, uint256 amountLimit, bytes path, bool payerIsUser,
  # uint256[] minHopPriceX36)`.
  @v3_swap_input_types [
    :address,
    {:uint, 256},
    {:uint, 256},
    :bytes,
    :bool,
    {:array, {:uint, 256}}
  ]

  @typedoc "A built plan: the packed action bytes and the per-action abi params."
  @type plan :: {actions :: binary(), params :: [binary(), ...]}

  @typedoc "A Universal Router command: its command byte and its abi-encoded input."
  @type command :: {byte(), binary()}

  @typedoc """
  Options for the single-hop swap planners.

    * `:recipient` — hex address to pay the swap output to. When omitted, the
      output goes to the transaction's `msg.sender` via `TAKE_ALL`.
    * `:min_hop_price_x36` — the swap's `minHopPriceX36`: the lowest accepted
      output amount times 10^36 divided by the input amount, in raw token units.
      Defaults to `0`, no limit.
  """
  @type swap_opts :: [recipient: String.t(), min_hop_price_x36: non_neg_integer()]

  @typedoc """
  Options for `v3_swap_exact_in/4` and `v3_swap_exact_out/4`.

    * `:recipient` — hex address to pay the output to. Defaults to the
      `MSG_SENDER` sentinel (`address(1)`), which the router resolves to the
      transaction's `msg.sender`.
    * `:payer_is_user` — `true` (the default) pulls the input from `msg.sender`
      through Permit2; `false` pays it from the router's own balance (after a
      `wrap_eth/2` or an earlier command).
    * `:min_hop_prices_x36` — the `minHopPriceX36` array: per pool, in trading
      order (input to output), the lowest accepted output amount of that hop
      times 10^36 divided by its input amount. When not empty it must hold one
      entry per pool on the path. Defaults to `[]`, no limit.
  """
  @type v3_swap_opts :: [
          recipient: String.t(),
          payer_is_user: boolean(),
          min_hop_prices_x36: [non_neg_integer()]
        ]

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
          PoolKey.t(),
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

  `min_hop_price_x36:` sets the swap's price limit; the router reverts with
  `V4TooLittleReceivedPerHopSingle` below it.
  """
  @spec swap_exact_in_single(
          PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer()
        ) :: plan()
  @spec swap_exact_in_single(
          PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer(),
          swap_opts()
        ) :: plan()
  def swap_exact_in_single(pool_key, zero_for_one, amount_in, amount_out_min, opts \\ []) do
    {input_currency, output_currency} = swap_currencies(pool_key, zero_for_one)

    swap_params =
      swap_single_params(pool_key, zero_for_one, amount_in, amount_out_min, opts)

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
      exact-output guarantee, as `TAKE_ALL`'s minimum would; the router itself
      also reverts with `V4ExactOutputUnfilled` on a partial fill.

  `min_hop_price_x36:` sets the swap's price limit; the router reverts with
  `V4TooMuchRequestedPerHopSingle` below it.
  """
  @spec swap_exact_out_single(
          PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer()
        ) :: plan()
  @spec swap_exact_out_single(
          PoolKey.t(),
          boolean(),
          non_neg_integer(),
          non_neg_integer(),
          swap_opts()
        ) :: plan()
  def swap_exact_out_single(pool_key, zero_for_one, amount_out, amount_in_max, opts \\ []) do
    {input_currency, output_currency} = swap_currencies(pool_key, zero_for_one)

    swap_params =
      swap_single_params(pool_key, zero_for_one, amount_out, amount_in_max, opts)

    {take_code, take_param} =
      case Keyword.get(opts, :recipient) do
        nil -> {@take_all, take_all_params(output_currency, amount_out)}
        recipient -> {@take, take_params(output_currency, recipient, amount_out)}
      end

    {pack([@swap_exact_out_single, @settle_all, take_code]),
     [swap_params, settle_all_params(input_currency, amount_in_max), take_param]}
  end

  # === V3 swap commands =====================================================

  @doc """
  Encodes a V3 swap path: `token | fee | token | ... | token`, each token 20
  bytes and each fee a 3-byte `uint24`.

  `tokens` are hex addresses and `fees` the pool fees between them, so there is
  one fee fewer than tokens. An exact-input swap takes the path in trading order
  (input token first); an exact-output swap takes it reversed (output token
  first), as v3-periphery's routers do.

  ## Examples

      iex> weth = "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
      iex> usdc = "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
      iex> path = Uniswap.V4.Planner.v3_path([weth, usdc], [500])
      iex> byte_size(path)
      43
      iex> binary_part(path, 20, 3)
      <<0, 1, 244>>
  """
  @spec v3_path([String.t(), ...], [non_neg_integer()]) :: binary()
  def v3_path([first | rest] = tokens, fees) when length(tokens) == length(fees) + 1 do
    rest
    |> Enum.zip(fees)
    |> Enum.reduce(addr(first), fn {token, fee}, path ->
      <<path::binary, fee::size(@v3_fee_bits), addr(token)::binary>>
    end)
  end

  @doc """
  Builds a Universal Router `V3_SWAP_EXACT_IN` (`0x00`) command: swap exactly
  `amount_in` along `path` (in trading order, see `v3_path/2`), reverting with
  `V3TooLittleReceived` if the output is below `amount_out_min`.

  The input is `abi.encode(address recipient, uint256 amountIn,
  uint256 amountOutMin, bytes path, bool payerIsUser,
  uint256[] minHopPriceX36)`; see `t:v3_swap_opts/0` for the defaults. A hop
  below its `minHopPriceX36` reverts with `V3TooLittleReceivedPerHop`. Returns a
  `t:command/0` for `universal_router_execute_commands/2`.
  """
  @spec v3_swap_exact_in(binary(), non_neg_integer(), non_neg_integer()) :: {0x00, binary()}
  @spec v3_swap_exact_in(binary(), non_neg_integer(), non_neg_integer(), v3_swap_opts()) ::
          {0x00, binary()}
  def v3_swap_exact_in(path, amount_in, amount_out_min, opts \\ []) do
    {@v3_swap_exact_in_command, v3_swap_input(path, amount_in, amount_out_min, opts)}
  end

  @doc """
  Builds a Universal Router `V3_SWAP_EXACT_OUT` (`0x01`) command: receive
  exactly `amount_out` along `path`, paying at most `amount_in_max`.

  `path` runs from the output token to the input token (`v3_path/2` over the
  reversed lists), while `:min_hop_prices_x36` stays in trading order. The input
  is `abi.encode(address recipient, uint256 amountOut, uint256 amountInMax,
  bytes path, bool payerIsUser, uint256[] minHopPriceX36)`; see
  `t:v3_swap_opts/0` for the defaults. A hop below its `minHopPriceX36` reverts
  with `V3TooMuchRequestedPerHop`. Returns a `t:command/0` for
  `universal_router_execute_commands/2`.
  """
  @spec v3_swap_exact_out(binary(), non_neg_integer(), non_neg_integer()) :: {0x01, binary()}
  @spec v3_swap_exact_out(binary(), non_neg_integer(), non_neg_integer(), v3_swap_opts()) ::
          {0x01, binary()}
  def v3_swap_exact_out(path, amount_out, amount_in_max, opts \\ []) do
    {@v3_swap_exact_out_command, v3_swap_input(path, amount_out, amount_in_max, opts)}
  end

  @doc """
  The recipient by which a Universal Router command pays the router itself, so
  that a later command of the same `execute` can use the money: `address(2)`.
  """
  @spec router_recipient() :: String.t()
  def router_recipient, do: @address_this

  @doc """
  Builds a Universal Router `WRAP_ETH` (`0x0b`) command: wrap exactly `amount` of
  the ETH the router holds, the transaction's `msg.value`, and pay the WETH to
  `recipient`.

  By default that is the router itself (`router_recipient/0`), for a swap with
  `payer_is_user: false` after it. The router reverts with `InsufficientETH` when
  it holds less than `amount`. The input is
  `abi.encode(address recipient, uint256 amount)`.
  """
  @spec wrap_eth(non_neg_integer()) :: {0x0B, binary()}
  @spec wrap_eth(non_neg_integer(), String.t()) :: {0x0B, binary()}
  def wrap_eth(amount, recipient \\ @address_this),
    do: {@wrap_eth_command, payment_input(recipient, amount)}

  @doc """
  Builds a Universal Router `UNWRAP_WETH` (`0x0c`) command: unwrap all the WETH
  the router holds and pay the ETH to `recipient`, by default the transaction's
  `msg.sender`.

  The router reverts with `InsufficientETH` when it holds less than
  `amount_min`. With `amount_min` `0` and no WETH in the router it does nothing,
  so it also returns what a swap paid by the router left. The input is
  `abi.encode(address recipient, uint256 amountMin)`.
  """
  @spec unwrap_weth(non_neg_integer()) :: {0x0C, binary()}
  @spec unwrap_weth(non_neg_integer(), String.t()) :: {0x0C, binary()}
  def unwrap_weth(amount_min, recipient \\ @msg_sender),
    do: {@unwrap_weth_command, payment_input(recipient, amount_min)}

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

    universal_router_execute_commands(commands, deadline)
  end

  @doc """
  Builds the Universal Router `execute(commands, inputs, deadline)` arguments for
  a list of commands (such as `v3_swap_exact_in/4`), run in order:
  `{packed command bytes, inputs, deadline}`.
  """
  @spec universal_router_execute_commands([command(), ...], non_neg_integer()) ::
          {binary(), [binary(), ...], non_neg_integer()}
  def universal_router_execute_commands([_ | _] = commands, deadline) do
    {pack(Enum.map(commands, &elem(&1, 0))), Enum.map(commands, &elem(&1, 1)), deadline}
  end

  # === Helpers ==============================================================

  defp swap_single_params(pool_key, zero_for_one, amount, amount_limit, opts) do
    min_hop_price_x36 = Keyword.get(opts, :min_hop_price_x36, @no_min_hop_price)

    encode(
      [@swap_single_params_type],
      [
        {pool_key_data(pool_key), zero_for_one, amount, amount_limit, min_hop_price_x36,
         @empty_hook_data}
      ]
    )
  end

  defp v3_swap_input(path, amount, amount_limit, opts) do
    encode(@v3_swap_input_types, [
      addr(Keyword.get(opts, :recipient, @msg_sender)),
      amount,
      amount_limit,
      path,
      Keyword.get(opts, :payer_is_user, true),
      Keyword.get(opts, :min_hop_prices_x36, @no_min_hop_prices)
    ])
  end

  defp swap_currencies(pool_key, true), do: {pool_key.currency_0, pool_key.currency_1}
  defp swap_currencies(pool_key, false), do: {pool_key.currency_1, pool_key.currency_0}

  # Native ETH always sorts as `currency_0`. When a liquidity op involves it, the
  # payer overpays via `msg.value` (mint/increase settle up to a maximum), so a
  # trailing `SWEEP` refunds the leftover native to `msg.sender`.
  defp maybe_native_sweep({codes, params}, currency) do
    if PoolKey.native_currency?(currency) do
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

  # `WRAP_ETH` and `UNWRAP_WETH` input: the recipient, then the amount.
  defp payment_input(recipient, amount),
    do: encode([:address, {:uint, 256}], [addr(recipient), amount])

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
