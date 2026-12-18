# Golden vectors from the Uniswap contracts

The tests of `Uniswap.Math.*`, `Uniswap.Tick.Bitmap`, `Uniswap.Pool.*` and
`Uniswap.V4.ProtocolFee` compare the Elixir port with the contracts it ports,
through the JSON files in `test/fixtures/pool/`. The Foundry projects here
produce those files by running the real Solidity:

| Project | Contracts | Compiler | Writes |
|---|---|---|---|
| `v3/` | v3-core `v1.0.0` | solc 0.7.6 | `v3_math.json`, `v3_pool.json` |
| `v4/` | v4-core `v4.0.0` | solc 0.8.26, via IR | `v4_math.json`, `v4_pool.json` |

`mix test` reads only the JSON: it needs neither forge nor the network.

## Regenerating

Requires git and [Foundry](https://getfoundry.sh). From the repository root:

```sh
test/fixtures/solidity/generate.sh
```

The script clones the two tags into `v3/lib/` and `v4/lib/` (with v4-core's
`forge-std` and `solmate` submodules; the V3 project borrows that
`forge-std`), runs the generators and copies the four files to
`test/fixtures/pool/`. forge installs the pinned compilers itself; to use
local ones, set `SOLC_V3` and `SOLC_V4` to the binaries' paths. The clones,
build output and raw `vectors/` are git-ignored.

The inputs are deterministic: hand-picked edge cases plus pseudo-random ones
drawn from a keccak chain with a fixed seed per file (`SEED` in each
generator), so regenerating from unchanged sources gives identical files.

## What the files hold

Every file is a JSON object of sections, each a list of items. Integers are
decimal strings. A reverted call records its revert data as hex in `err`.

* `*_math.json` (`V3Math.t.sol`, `V4Math.t.sol`): library calls with their
  inputs and outputs: `FullMath`, `SqrtPriceMath`, `SwapMath` (both modes and
  directions, fees up to 100% in V4, prices at the limits), `LiquidityMath`,
  `Tick.tickSpacingToMaxLiquidityPerTick`, `TickBitmap` scenarios and, for V4,
  `ProtocolFeeLibrary` and `TickMath`.
* `*_pool.json` (`V3Pool.t.sol`, `V4Pool.t.sol`): whole-pool sequences on a
  deployed `UniswapV3Pool` or the `PoolManager`. Each section is one pool: a
  `create` header with its fee and tick spacing, then one item per operation
  (initialize, mint and burn or modifyLiquidity, collect, swap, flash, donate,
  protocol and dynamic LP fee changes) with its inputs, its results or
  revert, and the pool's state after it. The state holds the price, tick,
  liquidity, protocol fee and fee-growth globals in full, and the ticks,
  bitmap words and positions that the operation changed; for a swap, the
  ticks it changed are the ticks it crossed.

  The sections are a scripted pool, seeded random pools, and `edge_*` pools
  aimed at the limits: protocol fees with dynamic LP fees up to 100%, swaps
  whose amount runs out exactly on an initialized tick, positions and prices
  at `MIN_TICK` and `MAX_TICK`, the per-tick liquidity cap, fee growth and
  owed amounts past their widths, a tick's net liquidity past `int128`,
  donations with no liquidity in range, `int256.min` amounts, and flash fees
  paid exactly rounded up or one short.
