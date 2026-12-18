// SPDX-License-Identifier: MIT
pragma solidity =0.7.6;
pragma abicoder v2;

import {UniswapV3Factory} from "v3-core/UniswapV3Factory.sol";
import {IUniswapV3Pool} from "v3-core/interfaces/IUniswapV3Pool.sol";
import {IUniswapV3MintCallback} from "v3-core/interfaces/callback/IUniswapV3MintCallback.sol";
import {IUniswapV3SwapCallback} from "v3-core/interfaces/callback/IUniswapV3SwapCallback.sol";
import {IUniswapV3FlashCallback} from "v3-core/interfaces/callback/IUniswapV3FlashCallback.sol";
import {TestERC20} from "v3-core/test/TestERC20.sol";
import {TickMath} from "v3-core/libraries/TickMath.sol";
import {SqrtPriceMath} from "v3-core/libraries/SqrtPriceMath.sol";
import {Tick} from "v3-core/libraries/Tick.sol";

import {VectorWriter} from "./VectorWriter.sol";

/// @notice Whole-pool golden sequences against UniswapV3Pool at v3-core v1.0.0.
/// Each sequence is a JSON array: a header, then one item per operation with its inputs, its
/// outputs or revert data, and the pool state after it (slot0, liquidity and fee-growth globals
/// in full, and the ticks, bitmap words and positions the operation changed).
contract V3PoolVectors is VectorWriter, IUniswapV3MintCallback, IUniswapV3SwapCallback, IUniswapV3FlashCallback {
    uint256 internal constant SEED = 0x5633_9001;
    address internal constant ALICE = address(0xA11CE);
    int24 internal constant MIN_TICK = -887272;
    int24 internal constant MAX_TICK = 887272;
    uint160 internal constant MIN_SQRT = 4295128739;
    uint160 internal constant MAX_SQRT = 1461446703485210103287273052203988822378723970342;
    uint256 internal constant Q96 = 2 ** 96;

    UniswapV3Factory internal factory;
    IUniswapV3Pool internal pool;
    TestERC20 internal token0;
    TestERC20 internal token1;
    int24 internal spacing;

    int24[] internal trackedTicks;
    mapping(int24 => bool) internal isTracked;
    uint256[] internal posOwner;
    int24[] internal posLower;
    int24[] internal posUpper;
    mapping(bytes32 => bool) internal isTrackedPos;
    // Hash of each tick, bitmap word and position as last written, zero for an empty slot, so
    // each operation records only what it changed.
    mapping(bytes32 => bytes32) internal lastRecorded;

    function setUp() public {
        factory = new UniswapV3Factory();
        factory.enableFeeAmount(100, 1);
    }

    function testGenerate() public {
        _open("vectors/v3_pool.json", SEED);
        _scripted();
        _random("random_500_10", 500, 10, uint160(Q96 * 3 / 2), 90, 40);
        _random("random_100_1", 100, 1, uint160(Q96 * 11 / 10), 90, 700);
        _random("random_10000_200", 10000, 200, uint160(Q96 / 7), 60, 30);
        _edgeTokensOwedWrap();
        _edgeMaxLiquidityPerTick();
        _edgeEndsOnTick();
        _edgeMinMaxTicks();
        _edgeFlashRounding();
        _close();
    }

    // -------------------------------------------------------------- sequences

    function _scripted() internal {
        _newPool("scripted_3000_60", 3000, 60, uint160(Q96));
        _mint(0, -600, 600, 1e18);
        _mint(1, -120, 120, 5e17);
        _mint(0, -180, -60, 3e17);
        _mint(0, 60, 240, 2e17);
        _mint(1, -887220, 887220, 1e15);
        _mint(0, -61, 60, 1e15); // misaligned: reverts
        _mint(0, 60, 60, 1e15); // misordered: reverts
        _swap(true, 3e16, MIN_SQRT + 1);
        _swap(false, -2e16, MAX_SQRT - 1);
        // End exactly on an initialized tick going down: the stored tick is one below it.
        _swap(true, 1e30, TickMath.getSqrtRatioAtTick(-120));
        _mint(0, -120, 0, 4e17);
        _mint(1, -180, -120, 1e17);
        _swap(false, 1e12, MAX_SQRT - 1);
        _swap(true, 1e12, MIN_SQRT + 1);
        _burn(0, -600, 600, 4e17);
        _burn(1, -120, 120, 0);
        _burn(0, -180, -60, 0);
        _collect(0, -600, 600, type(uint128).max, 1);
        _collect(1, -120, 120, type(uint128).max, type(uint128).max);
        _setFeeProtocol(4, 5);
        _setFeeProtocol(3, 5); // invalid: reverts
        _swap(true, -1e16, MIN_SQRT + 1);
        _swap(false, 5e16, TickMath.getSqrtRatioAtTick(180));
        _swap(true, 1, MIN_SQRT + 1);
        _flash(1e15, 2e15, 7, 0);
        _flash(0, 1e9, 0, 1e6);
        _burn(1, -120, 120, 5e17);
        _burn(1, -120, 120, 1); // empty position: reverts
        _collect(1, -120, 120, type(uint128).max, type(uint128).max);
        _swap(true, 1e17, TickMath.getSqrtRatioAtTick(-60)); // limit already exceeded or out of order
        _swap(false, 0, MAX_SQRT - 1); // zero amount: reverts
        _swap(true, 1e40, MIN_SQRT); // limit out of bounds: reverts
        _swap(true, 1e40, MIN_SQRT + 1); // exhaust everything below
        _swap(false, 1e40, MAX_SQRT - 1); // and everything above
        _swap(true, -1e15, MIN_SQRT + 1);
        _burn(0, 60, 240, 2e17);
        _burn(1, -887220, 887220, 1e15);
        _setFeeProtocol(0, 0);
        _mint(0, -887220, -886020, 1e10);
        _mint(0, 886020, 887220, 1e10);
        _swap(true, 1e40, MIN_SQRT + 1);
        _swap(false, 1e40, MAX_SQRT - 1);
    }

    int256 internal center;
    int256 internal halfSteps;

    function _random(string memory name, uint24 fee, int24 spacing_, uint160 initPrice, uint256 ops, int256 half)
        internal
    {
        _newPool(name, fee, spacing_, initPrice);
        (, int24 tick,,,,,) = pool.slot0();
        center = (int256(tick) / spacing_) * spacing_;
        halfSteps = half;
        for (uint256 k = 0; k < ops; k++) {
            uint256 r = _rand() % 100;
            if (r < 28 || posOwner.length == 0) _randomMint();
            else if (r < 42) _randomBurn();
            else if (r < 49) _randomCollect();
            else if (r < 92) _randomSwap();
            else if (r < 97) _randomFlash();
            else _randomFeeProtocol();
        }
    }

    function _randomStep() internal returns (int256) {
        return int256(_rand() % uint256(2 * halfSteps + 1)) - halfSteps;
    }

    function _randomMint() internal {
        int256 a = _randomStep();
        int256 b = _randomStep();
        if (a == b) b = a + 1;
        if (a > b) (a, b) = (b, a);
        int24 lower = _clampTick(center + a * spacing);
        int24 upper = _clampTick(center + b * spacing);
        if (lower == upper) return;
        _mint(_rand() % 2, lower, upper, uint128(_randBits(70) + 1));
    }

    function _randomBurn() internal {
        uint256 i = _rand() % posOwner.length;
        uint128 liquidity = _positionLiquidity(i);
        uint256 kind = _rand() % 5;
        uint128 amount;
        if (kind == 0) amount = liquidity;
        else if (kind == 1) amount = 0;
        else if (kind == 2) amount = liquidity + 1;
        else amount = uint128(uint256(liquidity) * (_rand() % 100) / 100);
        _burn(posOwner[i], posLower[i], posUpper[i], amount);
    }

    function _randomCollect() internal {
        uint256 i = _rand() % posOwner.length;
        _collect(posOwner[i], posLower[i], posUpper[i], uint128(_randBits(64)), type(uint128).max);
    }

    function _randomSwap() internal {
        bool zeroForOne = _rand() % 2 == 0;
        int256 amount = int256(_randBits(_rand() % 4 == 0 ? 100 : 64));
        if (_rand() % 2 == 0) amount = -amount;
        _swap(zeroForOne, amount, _randomLimit(zeroForOne));
    }

    function _randomFlash() internal {
        uint256 amount0 = token0.balanceOf(address(pool)) / (1 + (_rand() % 8));
        uint256 amount1 = _rand() % 3 == 0 ? 0 : token1.balanceOf(address(pool)) / (1 + (_rand() % 8));
        _flash(amount0, amount1, int256(_rand() % 1e6), _rand() % 2 == 0 ? 0 : int256(_rand() % 1e9));
    }

    function _randomFeeProtocol() internal {
        uint8[4] memory choices = [uint8(0), 4, 7, 10];
        _setFeeProtocol(choices[_rand() % 4], choices[_rand() % 4]);
    }

    function _randomLimit(bool zeroForOne) internal returns (uint160) {
        uint256 kind = _rand() % 4;
        if (kind <= 1) return zeroForOne ? MIN_SQRT + 1 : MAX_SQRT - 1;
        if (kind == 2) return TickMath.getSqrtRatioAtTick(_clampTick(center + _randomStep() * spacing));
        (uint160 price,,,,,,) = pool.slot0();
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

    uint128 internal constant U128_MAX = type(uint128).max;

    function _price() internal view returns (uint160 price) {
        (price,,,,,,) = pool.slot0();
    }

    /// Fee growth and tokens owed past 2^128: fee growth wraps, owed amounts wrap in uint128.
    function _edgeTokensOwedWrap() internal {
        _newPool("edge_tokens_owed_wrap", 3000, 60, uint160(Q96));
        _mint(0, -60, 60, 1);
        _flash(0, 0, int256(U128_MAX), int256(U128_MAX));
        _burn(0, -60, 60, 0);
        _flash(0, 0, int256(U128_MAX), 0);
        _burn(0, -60, 60, 0);
        _setFeeProtocol(4, 4);
        _flash(0, 0, int256(U128_MAX), int256(U128_MAX));
        _burn(0, -60, 60, 0);
        _flash(0, 0, int256(uint256(1) << 129), 0); // fee growth overflows mulDiv: reverts
        _collect(0, -60, 60, U128_MAX, U128_MAX);
        _mint(1, -120, 120, 1);
        _swap(true, 1000, MIN_SQRT + 1);
        _swap(false, 1000, MAX_SQRT - 1);
        _swap(true, -3, MIN_SQRT + 1);
        _burn(0, -60, 60, 1);
        _burn(1, -120, 120, 1);
        _collect(0, -60, 60, U128_MAX, U128_MAX);
        _collect(1, -120, 120, U128_MAX, U128_MAX);
    }

    /// The per-tick liquidity cap (`LO`).
    function _edgeMaxLiquidityPerTick() internal {
        _newPool("edge_max_liquidity_per_tick", 3000, 60, uint160(Q96));
        uint128 max = Tick.tickSpacingToMaxLiquidityPerTick(60);
        _mint(0, -60, 60, max);
        _mint(0, -60, 120, 1); // reverts
        _mint(1, -120, 60, 1); // reverts
        _burn(0, -60, 60, 1);
        _mint(0, -60, 120, 1);
        _mint(1, -120, 60, 1);
        _swap(true, 1e30, MIN_SQRT + 1);
        _swap(false, 1e30, MAX_SQRT - 1);
    }

    /// Swaps whose amount runs out exactly on an initialized tick, each followed by a mint whose
    /// range membership depends on the stored tick.
    function _edgeEndsOnTick() internal {
        _newPool("edge_ends_on_tick", 3000, 60, uint160(Q96));
        _mint(0, -600, 600, 1e18);
        _mint(0, -120, 120, 5e17);
        _mint(0, -180, -60, 3e17);
        _mint(0, 60, 240, 2e17);
        uint256 out1 =
            SqrtPriceMath.getAmount1Delta(TickMath.getSqrtRatioAtTick(-60), _price(), pool.liquidity(), false);
        _swap(true, -int256(out1), MIN_SQRT + 1);
        _mint(1, -60, 60, 1e17);
        _mint(1, -120, -60, 1e17);
        _flash(1e12, 1e12, 5, 5);
        _swap(false, 1, MAX_SQRT - 1);
        uint256 out0 =
            SqrtPriceMath.getAmount0Delta(_price(), TickMath.getSqrtRatioAtTick(60), pool.liquidity(), false);
        _swap(false, -int256(out0), MAX_SQRT - 1);
        _mint(1, 0, 60, 1e17);
        _mint(1, 60, 120, 1e17);
        _swap(true, 1, MIN_SQRT + 1);
        uint256 in0 =
            SqrtPriceMath.getAmount0Delta(TickMath.getSqrtRatioAtTick(-120), _price(), pool.liquidity(), true);
        uint256 fee0 = (in0 * 3000 + 997000 - 1) / 997000;
        _swap(true, int256(in0 + fee0), MIN_SQRT + 1);
        _swap(true, int256(in0 + fee0 + 1), MIN_SQRT + 1);
        _swap(false, 1e30, TickMath.getSqrtRatioAtTick(240));
        _mint(0, 240, 300, 1e15);
        _swap(true, 1e30, TickMath.getSqrtRatioAtTick(-180));
        _mint(0, -240, -180, 1e15);
        _swap(false, -7, MAX_SQRT - 1);
        _swap(true, type(int256).min, MIN_SQRT + 1);
        _swap(false, type(int256).min, MAX_SQRT - 1);
    }

    /// Positions at MIN_TICK and MAX_TICK, on a pool initialized at the lowest price.
    function _edgeMinMaxTicks() internal {
        _newPool("edge_min_max_ticks", 100, 1, MIN_SQRT);
        _mint(0, MIN_TICK, MIN_TICK + 100, 1e18);
        _mint(1, MIN_TICK, MAX_TICK, 1e15);
        _mint(0, MAX_TICK - 100, MAX_TICK, 1e18);
        _swap(false, 1e12, MAX_SQRT - 1);
        _swap(true, 1e30, MIN_SQRT + 1);
        _swap(false, 1e40, MAX_SQRT - 1);
        _mint(0, MAX_TICK - 1, MAX_TICK, 1e10);
        _flash(1e6, 1e6, 0, 0);
        _swap(true, 1e40, MIN_SQRT + 1);
        _mint(1, MIN_TICK, MIN_TICK + 1, 1e10);
        _swap(false, -1e5, MAX_SQRT - 1);
        _burn(0, MIN_TICK, MIN_TICK + 100, 1e18);
        _burn(1, MIN_TICK, MAX_TICK, 1e15);
        _burn(0, MAX_TICK - 100, MAX_TICK, 1e18);
    }

    /// Flash fees round up: paying the rounded-up fee succeeds, one less reverts (`F0`, `F1`).
    /// The amounts make the exact fee fractional, so rounding down would differ.
    function _edgeFlashRounding() internal {
        _newPool("edge_flash_rounding", 3000, 60, uint160(Q96));
        _mint(0, -600, 600, 1e18);
        _flash(1e15 + 1, 1e15 + 1, 0, 0);
        _flash(1e15 + 1, 1e15 + 1, -1, 0); // reverts F0
        _flash(1e15 + 1, 1e15 + 1, 0, -1); // reverts F1
        _flash(333, 0, 0, 0); // fee 0.999 rounds up to 1
        _flash(333, 0, -1, 0); // pays nothing: reverts F0
        _flash(0, 333, 0, -1); // reverts F1
        _flash(1, 1, 0, 0);
    }

    // ------------------------------------------------------------- operations

    function _newPool(string memory name, uint24 fee, int24 spacing_, uint160 initPrice) internal {
        TestERC20 a = new TestERC20(2 ** 200);
        TestERC20 b = new TestERC20(2 ** 200);
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        pool = IUniswapV3Pool(factory.createPool(address(token0), address(token1), fee));
        spacing = spacing_;
        for (uint256 k = 0; k < trackedTicks.length; k++) {
            isTracked[trackedTicks[k]] = false;
        }
        delete trackedTicks;
        for (uint256 k = 0; k < posOwner.length; k++) {
            isTrackedPos[_posKey(posOwner[k], posLower[k], posUpper[k])] = false;
        }
        delete posOwner;
        delete posLower;
        delete posUpper;
        token0.transfer(ALICE, 2 ** 100);
        token1.transfer(ALICE, 2 ** 100);

        _section(name);
        _item(
            string(
                abi.encodePacked(
                    '{"op":"create","fee":', _u(fee), ',"tick_spacing":', _i(spacing_), "}"
                )
            )
        );
        string memory head = string(abi.encodePacked('{"op":"initialize","sqrt_price":', _u(initPrice)));
        try pool.initialize(initPrice) {
            _item(string(abi.encodePacked(head, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _mint(uint256 owner, int24 lower, int24 upper, uint128 amount) internal {
        _track(lower);
        _track(upper);
        _trackPos(owner, lower, upper);
        string memory head = string(
            abi.encodePacked(
                '{"op":"mint","owner":', _u(owner), ',"tick_lower":', _i(lower), ',"tick_upper":', _i(upper), ',"amount":', _u(amount)
            )
        );
        try pool.mint(_ownerAddress(owner), lower, upper, amount, "") returns (uint256 a0, uint256 a1) {
            _item(
                string(abi.encodePacked(head, ',"amount_0":', _u(a0), ',"amount_1":', _u(a1), ',"state":', _state(), "}"))
            );
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _burn(uint256 owner, int24 lower, int24 upper, uint128 amount) internal {
        _trackPos(owner, lower, upper);
        string memory head = string(
            abi.encodePacked(
                '{"op":"burn","owner":', _u(owner), ',"tick_lower":', _i(lower), ',"tick_upper":', _i(upper), ',"amount":', _u(amount)
            )
        );
        if (owner == 1) VM.prank(ALICE);
        try pool.burn(lower, upper, amount) returns (uint256 a0, uint256 a1) {
            _item(
                string(abi.encodePacked(head, ',"amount_0":', _u(a0), ',"amount_1":', _u(a1), ',"state":', _state(), "}"))
            );
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _collect(uint256 owner, int24 lower, int24 upper, uint128 req0, uint128 req1) internal {
        string memory head = string(
            abi.encodePacked(
                '{"op":"collect","owner":',
                _u(owner),
                ',"tick_lower":',
                _i(lower),
                ',"tick_upper":',
                _i(upper),
                ',"amount_0_requested":',
                _u(req0),
                ',"amount_1_requested":',
                _u(req1)
            )
        );
        if (owner == 1) VM.prank(ALICE);
        try pool.collect(_ownerAddress(owner), lower, upper, req0, req1) returns (uint128 a0, uint128 a1) {
            _item(
                string(abi.encodePacked(head, ',"amount_0":', _u(a0), ',"amount_1":', _u(a1), ',"state":', _state(), "}"))
            );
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
        (uint128 p0, uint128 p1) = pool.protocolFees();
        try pool.swap(address(this), zeroForOne, amountSpecified, limit, "") returns (int256 a0, int256 a1) {
            (uint128 q0, uint128 q1) = pool.protocolFees();
            uint256 protocolFee = zeroForOne ? uint256(q0 - p0) : uint256(q1 - p1);
            _item(
                string(
                    abi.encodePacked(
                        head,
                        ',"amount_0":',
                        _i(a0),
                        ',"amount_1":',
                        _i(a1),
                        ',"protocol_fee":',
                        _u(protocolFee),
                        ',"state":',
                        _state(),
                        "}"
                    )
                )
            );
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    /// Lends the amounts and pays back each with its fee, rounded up as the pool rounds it, plus
    /// `extra` (negative to underpay).
    function _flash(uint256 amount0, uint256 amount1, int256 extra0, int256 extra1) internal {
        uint256 fee = pool.fee();
        uint256 paid0 = uint256(int256((amount0 * fee + 1e6 - 1) / 1e6) + extra0);
        uint256 paid1 = uint256(int256((amount1 * fee + 1e6 - 1) / 1e6) + extra1);
        string memory head = string(
            abi.encodePacked(
                '{"op":"flash","amount_0":',
                _u(amount0),
                ',"amount_1":',
                _u(amount1),
                ',"paid_0":',
                _u(paid0),
                ',"paid_1":',
                _u(paid1)
            )
        );
        (uint128 p0, uint128 p1) = pool.protocolFees();
        try pool.flash(address(this), amount0, amount1, abi.encode(amount0, amount1, extra0, extra1)) {
            (uint128 q0, uint128 q1) = pool.protocolFees();
            _item(
                string(
                    abi.encodePacked(
                        head,
                        ',"protocol_fee_0":',
                        _u(q0 - p0),
                        ',"protocol_fee_1":',
                        _u(q1 - p1),
                        ',"state":',
                        _state(),
                        "}"
                    )
                )
            );
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    function _setFeeProtocol(uint8 fee0, uint8 fee1) internal {
        string memory head =
            string(abi.encodePacked('{"op":"set_fee_protocol","fee_protocol_0":', _u(fee0), ',"fee_protocol_1":', _u(fee1)));
        try pool.setFeeProtocol(fee0, fee1) {
            _item(string(abi.encodePacked(head, ',"state":', _state(), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), ',"state":', _state(), "}")));
        }
    }

    // -------------------------------------------------------------- callbacks

    function uniswapV3MintCallback(uint256 amount0, uint256 amount1, bytes calldata) external override {
        if (amount0 > 0) token0.transfer(msg.sender, amount0);
        if (amount1 > 0) token1.transfer(msg.sender, amount1);
    }

    function uniswapV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external override {
        if (amount0 > 0) token0.transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) token1.transfer(msg.sender, uint256(amount1));
    }

    function uniswapV3FlashCallback(uint256 fee0, uint256 fee1, bytes calldata data) external override {
        (uint256 amount0, uint256 amount1, int256 extra0, int256 extra1) =
            abi.decode(data, (uint256, uint256, int256, int256));
        token0.transfer(msg.sender, uint256(int256(amount0 + fee0) + extra0));
        token1.transfer(msg.sender, uint256(int256(amount1 + fee1) + extra1));
    }

    // ------------------------------------------------------------------ state

    function _ownerAddress(uint256 owner) internal view returns (address) {
        return owner == 0 ? address(this) : ALICE;
    }

    function _posKey(uint256 owner, int24 lower, int24 upper) internal view returns (bytes32) {
        return keccak256(abi.encodePacked(_ownerAddress(owner), lower, upper));
    }

    function _track(int24 tick) internal {
        if (!isTracked[tick]) {
            isTracked[tick] = true;
            trackedTicks.push(tick);
        }
    }

    function _trackPos(uint256 owner, int24 lower, int24 upper) internal {
        bytes32 key = _posKey(owner, lower, upper);
        if (!isTrackedPos[key]) {
            isTrackedPos[key] = true;
            posOwner.push(owner);
            posLower.push(lower);
            posUpper.push(upper);
        }
    }

    function _positionLiquidity(uint256 i) internal view returns (uint128 liquidity) {
        (liquidity,,,,) = pool.positions(_posKey(posOwner[i], posLower[i], posUpper[i]));
    }

    function _state() internal returns (string memory) {
        (uint160 sqrtPrice, int24 tick,,,, uint8 feeProtocol,) = pool.slot0();
        string memory s = string(
            abi.encodePacked(
                '{"sqrt_price":',
                _u(sqrtPrice),
                ',"tick":',
                _i(tick),
                ',"fee_protocol":',
                _u(feeProtocol),
                ',"liquidity":',
                _u(pool.liquidity()),
                ',"fee_growth_global_0":',
                _u(pool.feeGrowthGlobal0X128()),
                ',"fee_growth_global_1":',
                _u(pool.feeGrowthGlobal1X128())
            )
        );
        return string(abi.encodePacked(s, ',"ticks":[', _ticks(), '],"bitmap":[', _words(), '],"positions":[', _positions(), "]}"));
    }

    function _changed(bytes32 key, bytes32 h) internal returns (bool) {
        if (lastRecorded[key] == h) return false;
        lastRecorded[key] = h;
        return true;
    }

    function _ticks() internal returns (string memory out) {
        for (uint256 k = 0; k < trackedTicks.length; k++) {
            int24 t = trackedTicks[k];
            (uint128 gross, int128 net, uint256 outside0, uint256 outside1,,,, bool initialized) = pool.ticks(t);
            bytes32 h = gross == 0 && !initialized && net == 0 && outside0 == 0 && outside1 == 0
                ? bytes32(0)
                : keccak256(abi.encode(gross, net, outside0, outside1, initialized));
            if (!_changed(keccak256(abi.encode("tick", pool, t)), h)) continue;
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
            uint256 value = pool.tickBitmap(word);
            if (!_changed(keccak256(abi.encode("word", pool, word)), bytes32(value))) continue;
            out = string(
                abi.encodePacked(out, bytes(out).length == 0 ? "" : ",", '{"word":', _i(word), ',"value":', _u(value), "}")
            );
        }
    }

    function _positions() internal returns (string memory out) {
        for (uint256 k = 0; k < posOwner.length; k++) {
            (uint128 liquidity, uint256 inside0, uint256 inside1, uint128 owed0, uint128 owed1) =
                pool.positions(_posKey(posOwner[k], posLower[k], posUpper[k]));
            bytes32 h = liquidity == 0 && inside0 == 0 && inside1 == 0 && owed0 == 0 && owed1 == 0
                ? bytes32(0)
                : keccak256(abi.encode(liquidity, inside0, inside1, owed0, owed1));
            if (!_changed(keccak256(abi.encode("position", _posKey(posOwner[k], posLower[k], posUpper[k]), pool)), h)) {
                continue;
            }
            string memory head = string(
                abi.encodePacked(
                    '{"owner":', _u(posOwner[k]), ',"tick_lower":', _i(posLower[k]), ',"tick_upper":', _i(posUpper[k])
                )
            );
            string memory body = string(
                abi.encodePacked(
                    ',"liquidity":',
                    _u(liquidity),
                    ',"fee_growth_inside_0_last":',
                    _u(inside0),
                    ',"fee_growth_inside_1_last":',
                    _u(inside1)
                )
            );
            string memory owed =
                string(abi.encodePacked(',"tokens_owed_0":', _u(owed0), ',"tokens_owed_1":', _u(owed1), "}"));
            out = string(abi.encodePacked(out, bytes(out).length == 0 ? "" : ",", head, body, owed));
        }
    }
}
