// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "v4-core/types/BalanceDelta.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {SqrtPriceMath} from "v4-core/libraries/SqrtPriceMath.sol";
import {Pool} from "v4-core/libraries/Pool.sol";
import {TestERC20} from "v4-core/test/TestERC20.sol";

import {VectorWriter} from "./VectorWriter.sol";

/// @notice Whole-pool golden sequences against the PoolManager at v4-core v4.0.0. Each sequence
/// is a JSON array: a header, then one item per operation with its inputs, its outputs or revert
/// data, and the pool state after it (slot0, liquidity and fee-growth globals in full, and the
/// ticks, bitmap words and positions the operation changed).
contract V4PoolVectors is VectorWriter, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using BalanceDeltaLibrary for BalanceDelta;

    uint256 internal constant SEED = 0x5634_9001;
    int24 internal constant MIN_TICK = -887272;
    int24 internal constant MAX_TICK = 887272;
    uint160 internal constant MIN_SQRT = 4295128739;
    uint160 internal constant MAX_SQRT = 1461446703485210103287273052203988822378723970342;
    uint256 internal constant Q96 = 2 ** 96;
    uint24 internal constant DYNAMIC_FEE = 0x800000;
    // A hook address with no permission bits: valid only for a dynamic-fee pool, and never called.
    address internal constant FLAGLESS_HOOK = address(uint160(1) << 100);
    bytes32 internal constant SWAP_EVENT = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");

    uint8 internal constant MODIFY = 0;
    uint8 internal constant SWAP = 1;
    uint8 internal constant DONATE = 2;

    IPoolManager internal manager;
    PoolKey internal key;
    PoolId internal id;
    int24 internal spacing;
    bool internal dynamicFee;

    int24[] internal trackedTicks;
    mapping(int24 => bool) internal isTracked;
    int24[] internal posLower;
    int24[] internal posUpper;
    uint256[] internal posSalt;
    mapping(bytes32 => bool) internal isTrackedPos;
    mapping(bytes32 => bytes32) internal lastRecorded;

    int256 internal center;
    int256 internal halfSteps;

    function setUp() public {
        manager = new PoolManager(address(this));
        manager.setProtocolFeeController(address(this));
    }

    function testGenerate() public {
        _open("vectors/v4_pool.json", SEED);
        _scripted();
        _random("random_500_10", 500, 10, uint160(Q96 * 3 / 2), 90, 40, (300 << 12) | 1000);
        _random("random_0_1", 0, 1, uint160(Q96 * 11 / 10), 90, 700, 0);
        _random("dynamic_fee_200", DYNAMIC_FEE, 200, uint160(Q96 / 7), 70, 30, 0);
        _random("max_fee_1000000_60", 1000000, 60, uint160(Q96), 50, 20, 0);
        _edgeDynamicAndProtocolFee();
        _edgeEndsOnTick();
        _edgeFeeGrowthWrap();
        _edgeFeeDeltaOverflow();
        _edgeMaxLiquidityPerTick();
        _edgeLiquidityNetOverflow();
        _edgeMinMaxTicks();
        _edgeInitAtMaxPrice();
        _edgeDonateWithoutLiquidity();
        _close();
    }

    // -------------------------------------------------------------- sequences

    function _scripted() internal {
        _newPool("scripted_3000_60", 3000, 60, uint160(Q96));
        _initialize(uint160(Q96)); // already initialized: reverts
        _modify(-600, 600, 1e18, 0);
        _modify(-120, 120, 5e17, 1);
        _modify(-180, -60, 3e17, 0);
        _modify(60, 240, 2e17, 0);
        _modify(-887220, 887220, 1e15, 2);
        _modify(-61, 60, 1e15, 0); // misaligned: reverts
        _modify(60, 60, 1e15, 0); // misordered: reverts
        _modify(-887280, 60, 1e15, 0); // below MIN_TICK: reverts
        _swap(true, -3e16, MIN_SQRT + 1);
        _swap(false, 2e16, MAX_SQRT - 1);
        // End exactly on an initialized tick going down: the stored tick is one below it.
        _swap(true, -1e30, TickMath.getSqrtPriceAtTick(-120));
        _modify(-120, 0, 4e17, 0);
        _modify(-180, -120, 1e17, 1);
        _donate(1e12, 0);
        _swap(false, -1e12, MAX_SQRT - 1);
        _swap(true, -1e12, MIN_SQRT + 1);
        _modify(-600, 600, -4e17, 0);
        _modify(-120, 120, 0, 1); // collect fees
        _modify(-180, -60, 0, 1); // empty position: reverts
        _setProtocolFee((400 << 12) | 1000);
        _setProtocolFee(1001); // too large: reverts
        _swap(true, 1e16, MIN_SQRT + 1);
        _swap(false, -5e16, TickMath.getSqrtPriceAtTick(180));
        _swap(true, -1, MIN_SQRT + 1);
        _donate(3e14, 7e14);
        _modify(-120, 120, -5e17, 1);
        _modify(-120, 120, -1, 1); // more than the position holds: reverts
        _swap(true, -1e17, TickMath.getSqrtPriceAtTick(600)); // limit already exceeded: reverts
        _swap(false, 0, MAX_SQRT - 1); // zero amount: reverts
        _swap(true, -1e40, MIN_SQRT); // limit out of bounds: reverts
        _swap(true, -1e40, MIN_SQRT + 1); // exhaust everything below
        _swap(false, -1e40, MAX_SQRT - 1); // and everything above
        _swap(true, 1e15, MIN_SQRT + 1);
        _modify(60, 240, -2e17, 0);
        _modify(-887220, 887220, -1e15, 2);
        _setProtocolFee(0);
        _modify(-887220, -886020, 1e10, 0);
        _modify(886020, 887220, 1e10, 0);
        _swap(true, -1e40, MIN_SQRT + 1);
        _swap(false, -1e40, MAX_SQRT - 1);
        _donate(1, 1);
    }

    function _random(
        string memory name,
        uint24 fee,
        int24 spacing_,
        uint160 initPrice,
        uint256 ops,
        int256 half,
        uint24 protocolFee
    ) internal {
        _newPool(name, fee, spacing_, initPrice);
        if (protocolFee != 0) _setProtocolFee(protocolFee);
        if (dynamicFee) _setLpFee(3000);
        (, int24 tick,,) = manager.getSlot0(id);
        center = (int256(tick) / spacing_) * spacing_;
        halfSteps = half;
        for (uint256 k = 0; k < ops; k++) {
            uint256 r = _rand() % 100;
            if (r < 28 || posLower.length == 0) _randomAdd();
            else if (r < 42) _randomRemove();
            else if (r < 84) _randomSwap();
            else if (r < 92) _randomDonate();
            else if (r < 96 || !dynamicFee) _randomProtocolFee();
            else _setLpFee(uint24(_pickFee()));
        }
    }

    function _pickFee() internal returns (uint256) {
        uint256 kind = _rand() % 5;
        if (kind == 0) return 0;
        if (kind == 1) return 1000000;
        return _rand() % 30000;
    }

    function _randomStep() internal returns (int256) {
        return int256(_rand() % uint256(2 * halfSteps + 1)) - halfSteps;
    }

    function _randomAdd() internal {
        int256 a = _randomStep();
        int256 b = _randomStep();
        if (a == b) b = a + 1;
        if (a > b) (a, b) = (b, a);
        int24 lower = _clampTick(center + a * spacing);
        int24 upper = _clampTick(center + b * spacing);
        if (lower == upper) return;
        _modify(lower, upper, int256(_randBits(70) + 1), _rand() % 3);
    }

    function _randomRemove() internal {
        uint256 i = _rand() % posLower.length;
        (uint128 liquidity,,) =
            manager.getPositionInfo(id, address(this), posLower[i], posUpper[i], bytes32(posSalt[i]));
        uint256 kind = _rand() % 5;
        int256 delta;
        if (kind == 0) delta = -int256(uint256(liquidity));
        else if (kind == 1) delta = 0;
        else if (kind == 2) delta = -int256(uint256(liquidity)) - 1;
        else delta = -int256(uint256(liquidity) * (_rand() % 100) / 100);
        _modify(posLower[i], posUpper[i], delta, posSalt[i]);
    }

    function _randomSwap() internal {
        bool zeroForOne = _rand() % 2 == 0;
        int256 amount = int256(_randBits(_rand() % 4 == 0 ? 100 : 64));
        if (_rand() % 2 == 0) amount = -amount;
        _swap(zeroForOne, amount, _randomLimit(zeroForOne));
    }

    function _randomDonate() internal {
        _donate(_rand() % 2 == 0 ? 0 : _randBits(60), _rand() % 3 == 0 ? 0 : _randBits(60));
    }

    function _randomProtocolFee() internal {
        uint24 zeroForOne = uint24(_rand() % 4 == 0 ? 0 : _rand() % 1001);
        uint24 oneForZero = uint24(_rand() % 4 == 0 ? 0 : _rand() % (_rand() % 8 == 0 ? 1200 : 1001));
        _setProtocolFee((oneForZero << 12) | zeroForOne);
    }

    function _randomLimit(bool zeroForOne) internal returns (uint160) {
        uint256 kind = _rand() % 4;
        if (kind <= 1) return zeroForOne ? MIN_SQRT + 1 : MAX_SQRT - 1;
        if (kind == 2) return TickMath.getSqrtPriceAtTick(_clampTick(center + _randomStep() * spacing));
        (uint160 price,,,) = manager.getSlot0(id);
        uint256 offset = uint256(price) / (1 + (_rand() % 10000));
        uint256 limit = zeroForOne ? uint256(price) - offset : uint256(price) + offset;
        if (limit <= MIN_SQRT) return MIN_SQRT + 1;
        if (limit >= MAX_SQRT) return MAX_SQRT - 1;
        return uint160(limit);
    }

    function _clampTick(int256 tick) internal view returns (int24) {
        int256 minUsable = (int256(MIN_TICK) / spacing) * spacing;
        int256 maxUsable = (int256(MAX_TICK) / spacing) * spacing;
        if (tick < minUsable) return int24(minUsable);
        if (tick > maxUsable) return int24(maxUsable);
        return int24(tick);
    }

    // ------------------------------------------------------------ edge cases

    int256 internal constant INT128_MAX = int256(uint256(type(uint128).max >> 1));

    function _price() internal view returns (uint160 price) {
        (price,,,) = manager.getSlot0(id);
    }

    function _liq() internal view returns (uint128) {
        return manager.getLiquidity(id);
    }

    /// A protocol fee with dynamic LP fees of 0, 50%, 99.9%, 999,999 pips and 100%, including
    /// exact output at the fee cap.
    function _edgeDynamicAndProtocolFee() internal {
        _newPool("edge_dynamic_and_protocol_fee", DYNAMIC_FEE, 60, uint160(Q96));
        _setLpFee(3000);
        _modify(-600, 600, 1e18, 0);
        _modify(-120, 120, 5e17, 0);
        _setProtocolFee((1000 << 12) | 1000);
        _setLpFee(999_999);
        _swap(true, 1e15, MIN_SQRT + 1); // exact output at a total fee of 100%: reverts
        _swap(false, 1e15, MAX_SQRT - 1); // reverts
        _swap(true, -1e15, MIN_SQRT + 1);
        _swap(false, -1e15, MAX_SQRT - 1);
        _setLpFee(0);
        _swap(true, -1e16, MIN_SQRT + 1);
        _swap(false, 1e16, MAX_SQRT - 1);
        _swap(true, 3e15, MIN_SQRT + 1);
        _setLpFee(1_000_000);
        _swap(true, -1e15, MIN_SQRT + 1);
        _swap(false, -12345, MAX_SQRT - 1);
        _swap(true, 5, MIN_SQRT + 1); // exact output at a 100% fee: reverts
        _setProtocolFee((7 << 12) | 999);
        _setLpFee(500_000);
        _swap(true, -1e18, MIN_SQRT + 1);
        _swap(false, 1e17, MAX_SQRT - 1);
        _swap(false, -1e18, TickMath.getSqrtPriceAtTick(120)); // the limit is not above the price: reverts
        _swap(true, 1e16, TickMath.getSqrtPriceAtTick(-120));
        _setLpFee(999_000);
        _swap(true, 7e14, MIN_SQRT + 1);
        _swap(false, -7e14, MAX_SQRT - 1);
        _setProtocolFee(0);
        _setLpFee(1_000_000);
        _swap(true, -1e10, MIN_SQRT + 1);
        _swap(true, 1e10, MIN_SQRT + 1); // reverts
    }

    /// Swaps whose amount runs out exactly on an initialized tick, both ways, each followed by
    /// modifies whose range membership depends on the stored tick, and a donate.
    function _edgeEndsOnTick() internal {
        _newPool("edge_ends_on_tick", 3000, 60, uint160(Q96));
        _modify(-600, 600, 1e18, 0);
        _modify(-120, 120, 5e17, 0);
        _modify(-180, -60, 3e17, 0);
        _modify(60, 240, 2e17, 0);
        // Exact output that ends on tick -60 going down: the stored tick is -61.
        uint256 out1 = SqrtPriceMath.getAmount1Delta(TickMath.getSqrtPriceAtTick(-60), _price(), _liq(), false);
        _swap(true, int256(out1), MIN_SQRT + 1);
        _modify(-60, 60, 1e17, 1); // range above the stored tick: token0 only
        _modify(-120, -60, 1e17, 2); // in range
        _donate(1e12, 1e12);
        _swap(false, -1, MAX_SQRT - 1);
        // Exact output that ends on tick 60 going up: the stored tick is 60.
        uint256 out0 = SqrtPriceMath.getAmount0Delta(_price(), TickMath.getSqrtPriceAtTick(60), _liq(), false);
        _swap(false, int256(out0), MAX_SQRT - 1);
        _modify(0, 60, 1e17, 3); // range below the stored tick: token1 only
        _modify(60, 120, 1e17, 4); // in range
        _donate(3e12, 0);
        _swap(true, -1, MIN_SQRT + 1);
        // Exact input sized to end on tick -120, then one more unit.
        uint256 in0 = SqrtPriceMath.getAmount0Delta(TickMath.getSqrtPriceAtTick(-120), _price(), _liq(), true);
        uint256 fee0 = (in0 * 3000 + 997000 - 1) / 997000;
        _swap(true, -int256(in0 + fee0), MIN_SQRT + 1);
        _swap(true, -int256(in0 + fee0 + 1), MIN_SQRT + 1);
        _swap(false, -1e30, TickMath.getSqrtPriceAtTick(240));
        _modify(240, 300, 1e15, 5);
        _swap(true, -1e30, TickMath.getSqrtPriceAtTick(-180));
        _modify(-240, -180, 1e15, 6);
        _swap(false, 7, MAX_SQRT - 1);
        _swap(true, type(int256).min, MIN_SQRT + 1);
        _swap(false, type(int256).min, MAX_SQRT - 1);
    }

    /// Global and inside fee growth past 2^256, from donations to one unit of liquidity.
    function _edgeFeeGrowthWrap() internal {
        _newPool("edge_fee_growth_wrap", 3000, 60, uint160(Q96));
        _modify(-60, 60, 1, 0);
        _donate(uint256(INT128_MAX), uint256(INT128_MAX));
        _modify(-60, 60, 0, 0);
        _donate(uint256(INT128_MAX), 0);
        _modify(-60, 60, 0, 0);
        _donate(uint256(INT128_MAX), uint256(INT128_MAX));
        _modify(-60, 60, 0, 0);
        _donate(0, uint256(INT128_MAX));
        _modify(-60, 60, 0, 0);
        _modify(-120, 120, 1, 1);
        _swap(true, -1000, MIN_SQRT + 1);
        _swap(false, -1000, MAX_SQRT - 1);
        _swap(true, 3, MIN_SQRT + 1);
        _modify(-60, 60, -1, 0);
        _modify(-120, 120, -1, 1);
    }

    /// Fees owed past int128: the caller's delta cannot be cast (`SafeCastOverflow`).
    function _edgeFeeDeltaOverflow() internal {
        _newPool("edge_fee_delta_overflow", 3000, 60, uint160(Q96));
        _modify(-60, 60, 2, 2);
        _donate(uint256(INT128_MAX), 0);
        _donate(uint256(INT128_MAX), 0);
        _modify(-60, 60, 0, 2); // reverts
        _modify(-60, 60, -2, 2); // reverts
        _modify(-60, 60, -1, 2); // the fees still do not fit: reverts
    }

    /// The per-tick liquidity cap (`TickLiquidityOverflow`).
    function _edgeMaxLiquidityPerTick() internal {
        _newPool("edge_max_liquidity_per_tick", 3000, 60, uint160(Q96));
        int256 max = int256(uint256(Pool.tickSpacingToMaxLiquidityPerTick(60)));
        _modify(-60, 60, max, 0);
        _modify(-60, 120, 1, 1); // reverts
        _modify(-120, 60, 1, 1); // reverts
        _modify(-60, 60, -1, 0);
        _modify(-60, 120, 1, 1);
        _modify(-120, 60, 1, 1);
        _swap(true, -1e30, MIN_SQRT + 1);
        _swap(false, -1e30, MAX_SQRT - 1);
    }

    /// A tick's net liquidity past int128 (checked arithmetic, panic 0x11), then the per-tick
    /// cap and an over-removal.
    function _edgeLiquidityNetOverflow() internal {
        _newPool("edge_liquidity_net_overflow", 3000, 32767, uint160(Q96));
        _modify(0, 32767, 1000, 0);
        _modify(0, 32767, INT128_MAX - 999, 0); // tick 0's net liquidity overflows: panics
        _modify(-32767, 0, INT128_MAX - 999, 0); // past the per-tick cap: reverts
        _modify(0, 32767, -1001, 0); // more than the position holds: reverts
    }

    /// Positions at MIN_TICK and MAX_TICK, on a pool initialized at the lowest price.
    function _edgeMinMaxTicks() internal {
        _newPool("edge_min_max_ticks", 500, 8, MIN_SQRT);
        _modify(MIN_TICK, MIN_TICK + 800, 1e18, 0);
        _modify(MIN_TICK, MAX_TICK, 1e15, 1);
        _modify(MAX_TICK - 800, MAX_TICK, 1e18, 2);
        _swap(true, -1, MIN_SQRT + 1); // the limit is not below the price: reverts
        _swap(false, -1e12, MAX_SQRT - 1);
        _swap(true, -1e30, MIN_SQRT + 1);
        _swap(false, -1e40, MAX_SQRT - 1);
        _modify(MAX_TICK - 8, MAX_TICK, 1e10, 3);
        _donate(1e6, 1e6);
        _swap(true, -1e40, MIN_SQRT + 1);
        _modify(MIN_TICK, MIN_TICK + 8, 1e10, 4);
        _swap(false, 1e5, MAX_SQRT - 1);
        _modify(MIN_TICK, MIN_TICK + 800, -1e18, 0);
        _modify(MIN_TICK, MAX_TICK, -1e15, 1);
        _modify(MAX_TICK - 800, MAX_TICK, -1e18, 2);
    }

    /// A pool initialized at the highest price.
    function _edgeInitAtMaxPrice() internal {
        _newPool("edge_init_at_max_price", 100, 1, MAX_SQRT - 1);
        _modify(MAX_TICK - 1, MAX_TICK, 1e18, 0);
        _modify(MIN_TICK, MAX_TICK, 1e12, 1);
        _swap(false, -1, MAX_SQRT - 1); // the limit is not above the price: reverts
        _swap(true, -1e10, MIN_SQRT + 1);
        _swap(false, -1e40, MAX_SQRT - 1);
        _swap(true, -1e40, MIN_SQRT + 1);
        _swap(false, -1e40, MAX_SQRT - 1);
    }

    /// Donations with no liquidity in range.
    function _edgeDonateWithoutLiquidity() internal {
        _newPool("edge_donate_without_liquidity", 3000, 60, uint160(Q96));
        _donate(1, 1); // reverts
        _modify(600, 1200, 1e18, 0);
        _donate(5, 5); // out of range: reverts
        _donate(0, 0); // reverts
        _modify(-60, 60, 1e18, 1);
        _donate(0, 0);
        _swap(true, -1e30, TickMath.getSqrtPriceAtTick(-60));
        _donate(7, 7); // the stored tick is -61, below the range: reverts
    }

    // ------------------------------------------------------------- operations

    function _newPool(string memory name, uint24 fee, int24 spacing_, uint160 initPrice) internal {
        TestERC20 a = new TestERC20(2 ** 200);
        TestERC20 b = new TestERC20(2 ** 200);
        (TestERC20 t0, TestERC20 t1) = address(a) < address(b) ? (a, b) : (b, a);
        dynamicFee = fee == DYNAMIC_FEE;
        key = PoolKey({
            currency0: Currency.wrap(address(t0)),
            currency1: Currency.wrap(address(t1)),
            fee: fee,
            tickSpacing: spacing_,
            hooks: IHooks(dynamicFee ? FLAGLESS_HOOK : address(0))
        });
        id = key.toId();
        spacing = spacing_;
        for (uint256 k = 0; k < trackedTicks.length; k++) {
            isTracked[trackedTicks[k]] = false;
        }
        delete trackedTicks;
        delete posLower;
        delete posUpper;
        delete posSalt;

        _section(name);
        _item(string(abi.encodePacked('{"op":"create","fee":', _u(fee), ',"tick_spacing":', _i(spacing_), "}")));
        _initialize(initPrice);
    }

    function _initialize(uint160 price) internal {
        string memory head = string(abi.encodePacked('{"op":"initialize","sqrt_price":', _u(price)));
        try manager.initialize(key, price) {
            _item(string(abi.encodePacked(head, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _modify(int24 lower, int24 upper, int256 delta, uint256 salt) internal {
        _track(lower);
        _track(upper);
        _trackPos(lower, upper, salt);
        string memory head = string(
            abi.encodePacked(
                '{"op":"modify","owner":"0","salt":',
                _u(salt),
                ',"tick_lower":',
                _i(lower),
                ',"tick_upper":',
                _i(upper),
                ',"liquidity_delta":',
                _i(delta)
            )
        );
        IPoolManager.ModifyLiquidityParams memory params = IPoolManager.ModifyLiquidityParams({
            tickLower: lower,
            tickUpper: upper,
            liquidityDelta: delta,
            salt: bytes32(salt)
        });
        try manager.unlock(abi.encode(MODIFY, abi.encode(params))) returns (bytes memory ret) {
            (BalanceDelta callerDelta, BalanceDelta fees) = abi.decode(ret, (BalanceDelta, BalanceDelta));
            string memory out = string(
                abi.encodePacked(
                    ',"delta_0":',
                    _i(callerDelta.amount0()),
                    ',"delta_1":',
                    _i(callerDelta.amount1()),
                    ',"fees_0":',
                    _i(fees.amount0()),
                    ',"fees_1":',
                    _i(fees.amount1())
                )
            );
            _item(string(abi.encodePacked(head, out, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _swap(bool zeroForOne, int256 amountSpecified, uint160 limit) internal {
        string memory head = string(
            abi.encodePacked(
                '{"op":"swap","zero_for_one":',
                _b(zeroForOne),
                ',"amount_specified":',
                _i(amountSpecified),
                ',"sqrt_price_limit":',
                _u(limit)
            )
        );
        Currency input = zeroForOne ? key.currency0 : key.currency1;
        uint256 accruedBefore = manager.protocolFeesAccrued(input);
        IPoolManager.SwapParams memory params =
            IPoolManager.SwapParams({zeroForOne: zeroForOne, amountSpecified: amountSpecified, sqrtPriceLimitX96: limit});
        VM.recordLogs();
        try manager.unlock(abi.encode(SWAP, abi.encode(params))) returns (bytes memory ret) {
            BalanceDelta delta = abi.decode(ret, (BalanceDelta));
            string memory out = string(
                abi.encodePacked(
                    ',"delta_0":',
                    _i(delta.amount0()),
                    ',"delta_1":',
                    _i(delta.amount1()),
                    ',"swap_fee":',
                    _u(_swapFeeFromLogs()),
                    ',"protocol_fee":',
                    _u(manager.protocolFeesAccrued(input) - accruedBefore)
                )
            );
            _item(string(abi.encodePacked(head, out, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            VM.getRecordedLogs();
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _swapFeeFromLogs() internal returns (uint256) {
        Vm.Log[] memory logs = VM.getRecordedLogs();
        for (uint256 k = 0; k < logs.length; k++) {
            if (logs[k].topics[0] == SWAP_EVENT) {
                (,,,,, uint24 fee) = abi.decode(logs[k].data, (int128, int128, uint160, uint128, int24, uint24));
                return fee;
            }
        }
        revert("no Swap event");
    }

    function _donate(uint256 amount0, uint256 amount1) internal {
        string memory head =
            string(abi.encodePacked('{"op":"donate","amount_0":', _u(amount0), ',"amount_1":', _u(amount1)));
        try manager.unlock(abi.encode(DONATE, abi.encode(amount0, amount1))) returns (bytes memory ret) {
            BalanceDelta delta = abi.decode(ret, (BalanceDelta));
            string memory out =
                string(abi.encodePacked(',"delta_0":', _i(delta.amount0()), ',"delta_1":', _i(delta.amount1())));
            _item(string(abi.encodePacked(head, out, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _setProtocolFee(uint24 packed) internal {
        string memory head = string(abi.encodePacked('{"op":"set_protocol_fee","protocol_fee":', _u(packed)));
        try manager.setProtocolFee(key, packed) {
            _item(string(abi.encodePacked(head, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _setLpFee(uint24 fee) internal {
        VM.prank(FLAGLESS_HOOK);
        manager.updateDynamicLPFee(key, fee);
        _item(string(abi.encodePacked('{"op":"set_lp_fee","lp_fee":', _u(fee), ',"state":', _state(), "}")));
    }

    // --------------------------------------------------------------- callback

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager));
        (uint8 action, bytes memory params) = abi.decode(data, (uint8, bytes));
        if (action == MODIFY) {
            IPoolManager.ModifyLiquidityParams memory p = abi.decode(params, (IPoolManager.ModifyLiquidityParams));
            (BalanceDelta callerDelta, BalanceDelta fees) = manager.modifyLiquidity(key, p, "");
            _settle(callerDelta);
            return abi.encode(callerDelta, fees);
        } else if (action == SWAP) {
            IPoolManager.SwapParams memory p = abi.decode(params, (IPoolManager.SwapParams));
            BalanceDelta delta = manager.swap(key, p, "");
            _settle(delta);
            return abi.encode(delta);
        } else {
            (uint256 amount0, uint256 amount1) = abi.decode(params, (uint256, uint256));
            BalanceDelta delta = manager.donate(key, amount0, amount1, "");
            _settle(delta);
            return abi.encode(delta);
        }
    }

    function _settle(BalanceDelta delta) internal {
        _settleCurrency(key.currency0, delta.amount0());
        _settleCurrency(key.currency1, delta.amount1());
    }

    function _settleCurrency(Currency currency, int128 amount) internal {
        if (amount < 0) {
            manager.sync(currency);
            TestERC20(Currency.unwrap(currency)).transfer(address(manager), uint256(uint128(-amount)));
            manager.settle();
        } else if (amount > 0) {
            manager.take(currency, address(this), uint256(uint128(amount)));
        }
    }

    // ------------------------------------------------------------------ state

    function _track(int24 tick) internal {
        if (!isTracked[tick]) {
            isTracked[tick] = true;
            trackedTicks.push(tick);
        }
    }

    function _trackPos(int24 lower, int24 upper, uint256 salt) internal {
        bytes32 k = keccak256(abi.encode(id, lower, upper, salt));
        if (!isTrackedPos[k]) {
            isTrackedPos[k] = true;
            posLower.push(lower);
            posUpper.push(upper);
            posSalt.push(salt);
        }
    }

    function _changed(bytes32 k, bytes32 h) internal returns (bool) {
        if (lastRecorded[k] == h) return false;
        lastRecorded[k] = h;
        return true;
    }

    function _state() internal returns (string memory) {
        (uint160 sqrtPrice, int24 tick, uint24 protocolFee, uint24 lpFee) = manager.getSlot0(id);
        (uint256 global0, uint256 global1) = manager.getFeeGrowthGlobals(id);
        string memory s = string(
            abi.encodePacked(
                '{"sqrt_price":',
                _u(sqrtPrice),
                ',"tick":',
                _i(tick),
                ',"protocol_fee":',
                _u(protocolFee),
                ',"lp_fee":',
                _u(lpFee),
                ',"liquidity":',
                _u(manager.getLiquidity(id))
            )
        );
        s = string(
            abi.encodePacked(s, ',"fee_growth_global_0":', _u(global0), ',"fee_growth_global_1":', _u(global1))
        );
        return string(
            abi.encodePacked(s, ',"ticks":[', _ticks(), '],"bitmap":[', _words(), '],"positions":[', _positions(), "]}")
        );
    }

    function _ticks() internal returns (string memory out) {
        for (uint256 k = 0; k < trackedTicks.length; k++) {
            int24 t = trackedTicks[k];
            (uint128 gross, int128 net, uint256 outside0, uint256 outside1) = manager.getTickInfo(id, t);
            bytes32 h = gross == 0 && net == 0 && outside0 == 0 && outside1 == 0
                ? bytes32(0)
                : keccak256(abi.encode(gross, net, outside0, outside1));
            if (!_changed(keccak256(abi.encode("tick", id, t)), h)) continue;
            string memory head = string(
                abi.encodePacked('{"tick":', _i(t), ',"liquidity_gross":', _u(gross), ',"liquidity_net":', _i(net))
            );
            string memory body = string(
                abi.encodePacked(
                    ',"fee_growth_outside_0":', _u(outside0), ',"fee_growth_outside_1":', _u(outside1), "}"
                )
            );
            out = string(abi.encodePacked(out, bytes(out).length == 0 ? "" : ",", head, body));
        }
    }

    function _words() internal returns (string memory out) {
        int16[] memory seen = new int16[](trackedTicks.length);
        uint256 count;
        for (uint256 k = 0; k < trackedTicks.length; k++) {
            int24 compressed = trackedTicks[k] / spacing;
            if (trackedTicks[k] < 0 && trackedTicks[k] % spacing != 0) compressed--;
            int16 word = int16(compressed >> 8);
            bool dup;
            for (uint256 j = 0; j < count; j++) {
                if (seen[j] == word) dup = true;
            }
            if (dup) continue;
            seen[count++] = word;
            uint256 value = manager.getTickBitmap(id, word);
            if (!_changed(keccak256(abi.encode("word", id, word)), bytes32(value))) continue;
            out = string(
                abi.encodePacked(out, bytes(out).length == 0 ? "" : ",", '{"word":', _i(word), ',"value":', _u(value), "}")
            );
        }
    }

    function _positions() internal returns (string memory out) {
        for (uint256 k = 0; k < posLower.length; k++) {
            (uint128 liquidity, uint256 inside0, uint256 inside1) =
                manager.getPositionInfo(id, address(this), posLower[k], posUpper[k], bytes32(posSalt[k]));
            bytes32 h = liquidity == 0 && inside0 == 0 && inside1 == 0
                ? bytes32(0)
                : keccak256(abi.encode(liquidity, inside0, inside1));
            if (!_changed(keccak256(abi.encode("position", id, posLower[k], posUpper[k], posSalt[k])), h)) continue;
            string memory head = string(
                abi.encodePacked(
                    '{"owner":"0","salt":',
                    _u(posSalt[k]),
                    ',"tick_lower":',
                    _i(posLower[k]),
                    ',"tick_upper":',
                    _i(posUpper[k])
                )
            );
            string memory body = string(
                abi.encodePacked(
                    ',"liquidity":',
                    _u(liquidity),
                    ',"fee_growth_inside_0_last":',
                    _u(inside0),
                    ',"fee_growth_inside_1_last":',
                    _u(inside1),
                    "}"
                )
            );
            out = string(abi.encodePacked(out, bytes(out).length == 0 ? "" : ",", head, body));
        }
    }
}
