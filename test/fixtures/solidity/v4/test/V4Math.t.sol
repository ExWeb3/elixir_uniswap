// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FullMath} from "v4-core/libraries/FullMath.sol";
import {SqrtPriceMath} from "v4-core/libraries/SqrtPriceMath.sol";
import {SwapMath} from "v4-core/libraries/SwapMath.sol";
import {LiquidityMath} from "v4-core/libraries/LiquidityMath.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {TickBitmap} from "v4-core/libraries/TickBitmap.sol";
import {Pool} from "v4-core/libraries/Pool.sol";
import {ProtocolFeeLibrary} from "v4-core/libraries/ProtocolFeeLibrary.sol";

import {VectorWriter} from "./VectorWriter.sol";

/// @notice External entry points to the v4-core libraries, so a revert can be caught.
contract V4MathWrapper {
    function mulDiv(uint256 a, uint256 b, uint256 d, bool up) external pure returns (uint256) {
        return up ? FullMath.mulDivRoundingUp(a, b, d) : FullMath.mulDiv(a, b, d);
    }

    function nextSqrtPrice(bool input, uint160 p, uint128 l, uint256 amount, bool zeroForOne)
        external
        pure
        returns (uint160)
    {
        return input
            ? SqrtPriceMath.getNextSqrtPriceFromInput(p, l, amount, zeroForOne)
            : SqrtPriceMath.getNextSqrtPriceFromOutput(p, l, amount, zeroForOne);
    }

    function amountDelta(uint8 token, uint160 a, uint160 b, uint128 l, bool up) external pure returns (uint256) {
        return token == 0 ? SqrtPriceMath.getAmount0Delta(a, b, l, up) : SqrtPriceMath.getAmount1Delta(a, b, l, up);
    }

    function amountDeltaSigned(uint8 token, uint160 a, uint160 b, int128 l) external pure returns (int256) {
        return token == 0 ? SqrtPriceMath.getAmount0Delta(a, b, l) : SqrtPriceMath.getAmount1Delta(a, b, l);
    }

    function swapStep(uint160 current, uint160 target, uint128 l, int256 remaining, uint24 fee)
        external
        pure
        returns (uint160, uint256, uint256, uint256)
    {
        return SwapMath.computeSwapStep(current, target, l, remaining, fee);
    }

    function addDelta(uint128 x, int128 y) external pure returns (uint128) {
        return LiquidityMath.addDelta(x, y);
    }

    function sqrtPriceAtTick(int24 tick) external pure returns (uint160) {
        return TickMath.getSqrtPriceAtTick(tick);
    }

    function tickAtSqrtPrice(uint160 p) external pure returns (int24) {
        return TickMath.getTickAtSqrtPrice(p);
    }
}

contract V4BitmapWrapper {
    mapping(int16 => uint256) public bitmap;

    function flip(int24 tick, int24 spacing) external {
        TickBitmap.flipTick(bitmap, tick, spacing);
    }

    function next(int24 tick, int24 spacing, bool lte) external view returns (int24, bool) {
        return TickBitmap.nextInitializedTickWithinOneWord(bitmap, tick, spacing, lte);
    }
}

/// @notice Golden vectors for the v4-core math libraries at v4.0.0.
contract V4MathVectors is VectorWriter {
    uint256 internal constant SEED = 0x5634;
    int24 internal constant MIN_TICK = -887272;
    int24 internal constant MAX_TICK = 887272;
    uint160 internal constant MIN_SQRT = 4295128739;
    uint160 internal constant MAX_SQRT = 1461446703485210103287273052203988822378723970342;
    uint256 internal constant MAX = type(uint256).max;
    uint256 internal constant Q96 = 2 ** 96;
    uint256 internal constant Q128 = 2 ** 128;

    V4MathWrapper internal w;

    function setUp() public {
        w = new V4MathWrapper();
    }

    function testGenerate() public {
        _open("vectors/v4_math.json", SEED);
        _mulDiv();
        _nextSqrtPrice();
        _amountDelta();
        _swapStep();
        _sqrtPriceTarget();
        _addDelta();
        _maxLiquidityPerTick();
        _bitmap();
        _protocolFee();
        _tickMath();
        _close();
    }

    // ---------------------------------------------------------------- FullMath

    function _mulDiv() internal {
        _section("mul_div");
        uint256[3][14] memory edges = [
            [uint256(0), 0, 1],
            [uint256(1), 1, 1],
            [MAX, MAX, MAX],
            [MAX, MAX, MAX - 1],
            [Q128, Q128, MAX],
            [MAX, 1, 0],
            [uint256(0), 0, 0],
            [uint256(2 ** 255), 2, 1],
            [uint256(2 ** 255), 2, 2],
            [Q96, Q96, 1],
            [Q128, 50 * Q128 / 100, 150 * Q128 / 100],
            [Q128, 35 * Q128, 8 * Q128],
            [uint256(535006138814359), 432862656469423142931042426214547535783388063929571229938474969, 2],
            [
                uint256(115792089237316195423570985008687907853269984659341747863450311749907997002549),
                115792089237316195423570985008687907853269984659341747863450311749907997002550,
                115792089237316195423570985008687907853269984653042931687443039491902864365164
            ]
        ];
        for (uint256 k = 0; k < edges.length; k++) {
            _mulDivItem(edges[k][0], edges[k][1], edges[k][2], false);
            _mulDivItem(edges[k][0], edges[k][1], edges[k][2], true);
        }
        for (uint256 k = 0; k < 300; k++) {
            uint256 a = _randBits(256);
            uint256 b = _randBits(256);
            uint256 d = _rand() % 4 == 0 ? _randBits(256) : _rand() >> (_rand() % 200);
            _mulDivItem(a, b, d, k % 2 == 0);
        }
    }

    function _mulDivItem(uint256 a, uint256 b, uint256 d, bool up) internal {
        string memory head =
            string(abi.encodePacked('{"a":', _u(a), ',"b":', _u(b), ',"d":', _u(d), ',"up":', _b(up)));
        try w.mulDiv(a, b, d, up) returns (uint256 r) {
            _item(string(abi.encodePacked(head, ',"r":', _u(r), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), "}")));
        }
    }

    // ----------------------------------------------------------- SqrtPriceMath

    function _randPrice() internal returns (uint160) {
        uint256 kind = _rand() % 4;
        if (kind == 0) return uint160(_randBits(160));
        int24 tick = int24(int256(_rand() % uint256(int256(2 * MAX_TICK + 1))) + MIN_TICK);
        uint160 p = TickMath.getSqrtPriceAtTick(tick);
        if (kind == 1) return p;
        if (kind == 2) return uint160(uint256(p) + (_rand() % 1000));
        return uint160(_randBits(96) + Q96 / 2);
    }

    function _nextSqrtPrice() internal {
        _section("next_sqrt_price");
        // v4-core test/libraries/SqrtPriceMath.t.sol cases.
        _nextItem(true, 0, 1, 0, true);
        _nextItem(true, 1, 0, 0, true);
        _nextItem(true, type(uint160).max, 1024, 1024, false);
        _nextItem(true, 1, 1, 2 ** 255, true);
        _nextItem(true, uint160(Q96), 1e17, 0, true);
        _nextItem(true, uint160(Q96), 1e17, 0, false);
        _nextItem(true, uint160(type(uint160).max), type(uint128).max, MAX - type(uint128).max, true);
        _nextItem(true, uint160(Q96), 1e18, 1e17, false);
        _nextItem(true, uint160(Q96), 1e18, 1e17, true);
        _nextItem(true, uint160(Q96), 1e19, 2 ** 100, true);
        _nextItem(true, uint160(Q96), 1, MAX / 2, true);
        _nextItem(false, 0, 1, 1, true);
        _nextItem(false, 1, 0, 1, true);
        _nextItem(false, 20282409603651670423947251286016, 1024, 4, false);
        _nextItem(false, 20282409603651670423947251286016, 1024, 5, false);
        _nextItem(false, 20282409603651670423947251286016, 1024, 262145, true);
        _nextItem(false, 20282409603651670423947251286016, 1024, 262144, true);
        _nextItem(false, 20282409603651670423947251286016, 1024, 262143, true);
        _nextItem(false, uint160(Q96), 1e17, 0, true);
        _nextItem(false, uint160(Q96), 1e17, 0, false);
        _nextItem(false, uint160(Q96), 1e18, 1e17, false);
        _nextItem(false, uint160(Q96), 1e18, 1e17, true);
        _nextItem(false, uint160(Q96), 1, MAX, true);
        _nextItem(false, uint160(Q96), 1, MAX, false);
        for (uint256 k = 0; k < 500; k++) {
            uint160 p = _randPrice();
            uint128 l = uint128(_randBits(128));
            uint256 amount = _rand() % 3 == 0 ? _randBits(256) : _randBits(_rand() % 2 == 0 ? 96 : 160);
            _nextItem(k % 2 == 0, p, l, amount, _rand() % 2 == 0);
        }
    }

    function _nextItem(bool input, uint160 p, uint128 l, uint256 amount, bool zeroForOne) internal {
        string memory head = string(
            abi.encodePacked(
                '{"input":',
                _b(input),
                ',"p":',
                _u(p),
                ',"l":',
                _u(l),
                ',"amount":',
                _u(amount),
                ',"zero_for_one":',
                _b(zeroForOne)
            )
        );
        try w.nextSqrtPrice(input, p, l, amount, zeroForOne) returns (uint160 r) {
            _item(string(abi.encodePacked(head, ',"r":', _u(r), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), "}")));
        }
    }

    function _amountDelta() internal {
        _section("amount_delta");
        _amountItem(0, uint160(Q96), 121268621280335616000000000000, 1e18, true);
        _amountItem(0, uint160(Q96), 121268621280335616000000000000, 1e18, false);
        _amountItem(0, 0, uint160(Q96), 1, true);
        _amountItem(0, uint160(Q96), uint160(Q96), 1e18, true);
        _amountItem(0, MIN_SQRT, MAX_SQRT, type(uint128).max, true);
        _amountItem(0, MIN_SQRT, MAX_SQRT, type(uint128).max, false);
        _amountItem(1, MIN_SQRT, MAX_SQRT, type(uint128).max, true);
        _amountItem(1, MIN_SQRT, MAX_SQRT, type(uint128).max, false);
        _amountItem(1, 0, type(uint160).max, type(uint128).max, true);
        for (uint256 k = 0; k < 400; k++) {
            _amountItem(uint8(k % 2), _randPrice(), _randPrice(), uint128(_randBits(128)), _rand() % 2 == 0);
        }
        _section("amount_delta_signed");
        _signedItem(0, MIN_SQRT, MAX_SQRT, type(int128).max);
        _signedItem(0, MIN_SQRT, MAX_SQRT, type(int128).min + 1);
        _signedItem(1, MIN_SQRT, MAX_SQRT, type(int128).max);
        _signedItem(1, MIN_SQRT, MAX_SQRT, type(int128).min + 1);
        for (uint256 k = 0; k < 200; k++) {
            int128 l = int128(int256(_randBits(127)));
            if (_rand() % 2 == 0) l = -l;
            _signedItem(uint8(k % 2), _randPrice(), _randPrice(), l);
        }
    }

    function _amountItem(uint8 token, uint160 a, uint160 b, uint128 l, bool up) internal {
        string memory head = string(
            abi.encodePacked(
                '{"token":', VM.toString(uint256(token)), ',"a":', _u(a), ',"b":', _u(b), ',"l":', _u(l), ',"up":', _b(up)
            )
        );
        try w.amountDelta(token, a, b, l, up) returns (uint256 r) {
            _item(string(abi.encodePacked(head, ',"r":', _u(r), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), "}")));
        }
    }

    function _signedItem(uint8 token, uint160 a, uint160 b, int128 l) internal {
        string memory head = string(
            abi.encodePacked('{"token":', VM.toString(uint256(token)), ',"a":', _u(a), ',"b":', _u(b), ',"l":', _i(l))
        );
        try w.amountDeltaSigned(token, a, b, l) returns (int256 r) {
            _item(string(abi.encodePacked(head, ',"r":', _i(r), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), "}")));
        }
    }

    // ---------------------------------------------------------------- SwapMath

    function _randFee() internal returns (uint24) {
        uint256 kind = _rand() % 12;
        if (kind == 0) return 0;
        if (kind == 1) return 1;
        if (kind == 2) return 100;
        if (kind == 3) return 500;
        if (kind == 4) return 3000;
        if (kind == 5) return 10000;
        if (kind == 6) return 100000;
        if (kind == 7) return 999999;
        if (kind == 8) return 1000000;
        return uint24(_rand() % 1000000);
    }

    function _swapStep() internal {
        _section("swap_step");
        // v4-core test/libraries/SwapMath.t.sol cases (exact input is negative in v4).
        uint160 one = uint160(Q96);
        _stepItem(one, 79623317895830914510639640423, 2e18, -1e18, 600);
        _stepItem(one, 79623317895830914510639640423, 2e18, 1e18, 600);
        _stepItem(one, 250541448375047931186413801569, 2e18, -1e18, 600);
        _stepItem(one, 250541448375047931186413801569, 2e18, 1e18, 600);
        _stepItem(
            417332158212080721273783715441582, 1452870262520218020823638996, 159344665391607089467575320103, 1, 1
        );
        _stepItem(2, 1, 1, -3915081100057732413702495386755767, 1);
        _stepItem(2413, 79887613182836312, 1985041575832132834610021537970, -10490, 1872);
        _stepItem(2508792619258634400000000000000000000, 1, 1, 1, 1);
        _stepItem(one, one, 1e18, 1e18, 3000);
        _stepItem(one, one, 1e18, -1e18, 3000);
        _stepItem(one, one / 2, 0, -1e18, 3000);
        _stepItem(one, one * 2, 0, 1e18, 3000);
        _stepItem(one, one / 2, 1e18, type(int256).max, 3000);
        _stepItem(one, one / 2, 1e18, type(int256).min, 3000);
        _stepItem(one, one / 2, 1e18, -1e18, 1000000);
        _stepItem(one, one / 2, 1e18, 1e18, 1000000);
        _stepItem(one, one, 1e18, -1e18, 1000000);
        _stepItem(one, one / 2, 0, -1e18, 1000000);
        for (uint256 k = 0; k < 800; k++) {
            uint160 current = _randPrice();
            uint160 target;
            uint256 kind = _rand() % 3;
            if (kind == 0) {
                target = _randPrice();
            } else {
                uint256 offset = uint256(current) / (1 + (_rand() % 100000));
                target = _rand() % 2 == 0
                    ? uint160(uint256(current) + offset > MAX_SQRT ? MAX_SQRT : uint256(current) + offset)
                    : uint160(offset >= uint256(current) ? MIN_SQRT : uint256(current) - offset);
            }
            uint128 l = uint128(_randBits(128));
            int256 remaining = int256(_randBits(kind == 2 ? 255 : 128) >> 1);
            if (_rand() % 2 == 0) remaining = -remaining;
            _stepItem(current, target, l, remaining, _randFee());
        }
    }

    function _stepItem(uint160 current, uint160 target, uint128 l, int256 remaining, uint24 fee) internal {
        string memory head = string(
            abi.encodePacked(
                '{"current":',
                _u(current),
                ',"target":',
                _u(target),
                ',"l":',
                _u(l),
                ',"remaining":',
                _i(remaining),
                ',"fee":',
                _u(fee)
            )
        );
        try w.swapStep(current, target, l, remaining, fee) returns (
            uint160 next, uint256 amountIn, uint256 amountOut, uint256 feeAmount
        ) {
            _item(
                string(
                    abi.encodePacked(
                        head,
                        ',"next":',
                        _u(next),
                        ',"amount_in":',
                        _u(amountIn),
                        ',"amount_out":',
                        _u(amountOut),
                        ',"fee_amount":',
                        _u(feeAmount),
                        "}"
                    )
                )
            );
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), "}")));
        }
    }

    function _sqrtPriceTarget() internal {
        _section("sqrt_price_target");
        for (uint256 k = 0; k < 60; k++) {
            uint160 next = _randPrice();
            uint160 limit = k % 5 == 0 ? next : _randPrice();
            bool zeroForOne = _rand() % 2 == 0;
            _item(
                string(
                    abi.encodePacked(
                        '{"zero_for_one":',
                        _b(zeroForOne),
                        ',"next":',
                        _u(next),
                        ',"limit":',
                        _u(limit),
                        ',"r":',
                        _u(SwapMath.getSqrtPriceTarget(zeroForOne, next, limit)),
                        "}"
                    )
                )
            );
        }
    }

    // ----------------------------------------------------------- LiquidityMath

    function _addDelta() internal {
        _section("add_delta");
        _addDeltaItem(1, 0);
        _addDeltaItem(1, -1);
        _addDeltaItem(1, 1);
        _addDeltaItem(0, -1);
        _addDeltaItem(3, -4);
        _addDeltaItem(type(uint128).max, 1);
        _addDeltaItem(type(uint128).max - 15, 15);
        _addDeltaItem(type(uint128).max - 15, 16);
        _addDeltaItem(type(uint128).max, type(int128).min);
        _addDeltaItem(0, type(int128).max);
        _addDeltaItem(2 ** 127, type(int128).min);
        for (uint256 k = 0; k < 150; k++) {
            uint128 x = uint128(_randBits(128));
            int128 y = int128(int256(_randBits(127)));
            if (_rand() % 2 == 0) y = -y;
            _addDeltaItem(x, y);
        }
    }

    function _addDeltaItem(uint128 x, int128 y) internal {
        string memory head = string(abi.encodePacked('{"x":', _u(x), ',"y":', _i(y)));
        try w.addDelta(x, y) returns (uint128 r) {
            _item(string(abi.encodePacked(head, ',"r":', _u(r), "}")));
        } catch (bytes memory err) {
            _item(string(abi.encodePacked(head, ',"err":', _hex(err), "}")));
        }
    }

    // ------------------------------------------------------------------- Tick

    function _maxLiquidityPerTick() internal {
        _section("max_liquidity_per_tick");
        int24[10] memory spacings = [int24(1), 2, 3, 7, 10, 60, 200, 16383, 32767, 887272];
        for (uint256 k = 0; k < spacings.length; k++) {
            _maxLiqItem(spacings[k]);
        }
        for (uint256 k = 0; k < 60; k++) {
            _maxLiqItem(int24(int256(1 + (_rand() % 32767))));
        }
    }

    function _maxLiqItem(int24 spacing) internal {
        _item(
            string(
                abi.encodePacked(
                    '{"spacing":',
                    VM.toString(int256(spacing)),
                    ',"r":',
                    _u(Pool.tickSpacingToMaxLiquidityPerTick(spacing)),
                    "}"
                )
            )
        );
    }

    // ------------------------------------------------------------- TickBitmap

    function _bitmap() internal {
        _section("tick_bitmap");
        int24[6] memory spacings = [int24(1), 10, 60, 200, 16383, 32767];
        for (uint256 k = 0; k < spacings.length; k++) {
            _bitmapScenario(spacings[k]);
        }
        _section("flip_tick_misaligned");
        V4BitmapWrapper bm = new V4BitmapWrapper();
        int24[3][4] memory misaligned = [[int24(1), 10, 0], [int24(-1), 10, 0], [int24(61), 60, 0], [int24(60), 60, 1]];
        for (uint256 k = 0; k < misaligned.length; k++) {
            bool ok = true;
            try bm.flip(misaligned[k][0], misaligned[k][1]) {}
            catch {
                ok = false;
            }
            _item(
                string(
                    abi.encodePacked(
                        '{"tick":',
                        VM.toString(int256(misaligned[k][0])),
                        ',"spacing":',
                        VM.toString(int256(misaligned[k][1])),
                        ',"ok":',
                        _b(ok),
                        "}"
                    )
                )
            );
        }
    }

    function _bitmapScenario(int24 spacing) internal {
        V4BitmapWrapper bm = new V4BitmapWrapper();
        int256 maxCompressed = int256(MAX_TICK) / spacing;
        int256 span = maxCompressed < 700 ? maxCompressed : int256(700);
        string memory flips = "";
        for (uint256 k = 0; k < 60; k++) {
            int24 tick;
            if (k == 0) tick = int24((-maxCompressed) * spacing);
            else if (k == 1) tick = int24(maxCompressed * spacing);
            else tick = int24((int256(_rand() % uint256(2 * span + 1)) - span) * spacing);
            uint256 times = _rand() % 5 == 0 ? 2 : 1;
            for (uint256 t = 0; t < times; t++) {
                bm.flip(tick, spacing);
                flips = string(abi.encodePacked(flips, bytes(flips).length == 0 ? "" : ",", _i(tick)));
            }
        }
        string memory queries = "";
        for (uint256 k = 0; k < 160; k++) {
            int24 tick;
            uint256 kind = _rand() % 4;
            if (kind == 0) {
                tick = int24(int256(_rand() % uint256(2 * (span + 300) * spacing + 1)) - (span + 300) * spacing);
            } else if (kind == 1) {
                int256 word = int256(_rand() % uint256(2 * (span / 256 + 2) + 1)) - (span / 256 + 2);
                tick = int24((word * 256) * spacing + int256(_rand() % 3) - 1);
            } else if (kind == 2) {
                tick = int24((int256(_rand() % uint256(2 * span + 1)) - span) * spacing);
            } else {
                tick = _rand() % 2 == 0 ? MIN_TICK + int24(int256(_rand() % 3)) : MAX_TICK - int24(int256(_rand() % 3));
            }
            if (tick < MIN_TICK) tick = MIN_TICK;
            if (tick > MAX_TICK) tick = MAX_TICK;
            bool lte = _rand() % 2 == 0;
            (int24 next, bool initialized) = bm.next(tick, spacing, lte);
            queries = string(
                abi.encodePacked(
                    queries,
                    bytes(queries).length == 0 ? "" : ",",
                    '{"tick":',
                    _i(tick),
                    ',"lte":',
                    _b(lte),
                    ',"next":',
                    _i(next),
                    ',"initialized":',
                    _b(initialized),
                    "}"
                )
            );
        }
        _item(
            string(
                abi.encodePacked(
                    '{"spacing":', VM.toString(int256(spacing)), ',"flips":[', flips, '],"queries":[', queries, "]}"
                )
            )
        );
    }

    // ------------------------------------------------------- ProtocolFeeLibrary

    function _protocolFee() internal {
        _section("calculate_swap_fee");
        uint16[4] memory protocolFees = [uint16(0), 1, 500, 1000];
        uint24[6] memory lpFees = [uint24(0), 1, 500, 3000, 999999, 1000000];
        for (uint256 a = 0; a < protocolFees.length; a++) {
            for (uint256 b = 0; b < lpFees.length; b++) {
                _swapFeeItem(protocolFees[a], lpFees[b]);
            }
        }
        for (uint256 k = 0; k < 80; k++) {
            _swapFeeItem(uint16(_rand() % 1001), uint24(_rand() % 1000001));
        }
        _section("valid_protocol_fee");
        uint24[8] memory packed = [uint24(0), 1000, 1001, 1000 << 12, 1001 << 12, (1000 << 12) | 1000, 0xffffff, 4095];
        for (uint256 k = 0; k < packed.length; k++) {
            _validItem(packed[k]);
        }
        for (uint256 k = 0; k < 40; k++) {
            _validItem(uint24(_rand() % (1 << 24)));
        }
    }

    function _swapFeeItem(uint16 protocolFee, uint24 lpFee) internal {
        _item(
            string(
                abi.encodePacked(
                    '{"protocol_fee":',
                    _u(protocolFee),
                    ',"lp_fee":',
                    _u(lpFee),
                    ',"r":',
                    _u(ProtocolFeeLibrary.calculateSwapFee(protocolFee, lpFee)),
                    "}"
                )
            )
        );
    }

    function _validItem(uint24 packed) internal {
        _item(
            string(
                abi.encodePacked(
                    '{"packed":', _u(packed), ',"valid":', _b(ProtocolFeeLibrary.isValidProtocolFee(packed)), "}"
                )
            )
        );
    }

    // ---------------------------------------------------------------- TickMath

    function _tickMath() internal {
        _section("sqrt_price_at_tick");
        for (uint256 k = 0; k < 120; k++) {
            int24 tick = int24(int256(_rand() % uint256(int256(2 * MAX_TICK + 1))) + MIN_TICK);
            if (k == 0) tick = MIN_TICK;
            if (k == 1) tick = MAX_TICK;
            _item(
                string(abi.encodePacked('{"tick":', _i(tick), ',"r":', _u(w.sqrtPriceAtTick(tick)), "}"))
            );
        }
        _section("tick_at_sqrt_price");
        for (uint256 k = 0; k < 120; k++) {
            uint160 p = uint160(uint256(MIN_SQRT) + (_randBits(160) % (uint256(MAX_SQRT) - MIN_SQRT)));
            if (k == 0) p = MIN_SQRT;
            if (k == 1) p = MAX_SQRT - 1;
            _item(string(abi.encodePacked('{"p":', _u(p), ',"r":', _i(w.tickAtSqrtPrice(p)), "}")));
        }
    }
}
