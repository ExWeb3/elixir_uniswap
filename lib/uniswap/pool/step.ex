defmodule Uniswap.Pool.Step do
  @moduledoc """
  One step of a swap, as `Uniswap.Pool.swap/4` executed it: one iteration of
  the contract's swap loop (`StepComputations` in v3-core and v4-core).

  A step moves the price from `sqrt_price_start_x96` to `sqrt_price_end_x96`
  at constant active `liquidity`, towards `tick_next`: the next initialized
  tick within the current bitmap word, or the word's last tick when none is
  initialized, clamped to the tick range. A step that reaches the price of
  `tick_next` crosses it if it is initialized (`crossed_tick`). The last step
  of a swap has `terminal?` set; it may also be one that reached its boundary.

  The step's fee is `lp_fee_amount + protocol_fee_amount`, in the input token.
  `fee_growth_global_x128` is the input token's fee-growth global after this
  step's LP fee was added; the value before the first step is the pool's
  global before the swap.
  """

  use TypedStruct

  typedstruct enforce: true do
    @typedoc "One step of a swap."

    field :sqrt_price_start_x96, non_neg_integer()
    field :sqrt_price_end_x96, non_neg_integer()
    field :tick_next, integer()
    field :tick_end, integer()
    field :liquidity, non_neg_integer()
    field :zero_for_one, boolean()
    field :amount_in, non_neg_integer()
    field :amount_out, non_neg_integer()
    field :lp_fee_amount, non_neg_integer()
    field :protocol_fee_amount, non_neg_integer()
    field :fee_growth_global_x128, non_neg_integer()
    field :crossed_tick, integer() | nil
    field :terminal?, boolean(), default: false
  end
end
