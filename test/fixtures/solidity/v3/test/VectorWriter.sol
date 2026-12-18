// SPDX-License-Identifier: MIT
pragma solidity >=0.7.6;
pragma abicoder v2;

import {Vm} from "forge-std/Vm.sol";

/// @notice Writes golden vectors as one JSON object of named arrays, one item per line, and
/// draws pseudo-random inputs from a keccak chain with a fixed seed. Integers are written as
/// decimal strings so no JSON reader rounds them. Shared by the v3-core and v4-core harnesses.
abstract contract VectorWriter {
    Vm internal constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    string private _path;
    bool private _firstSection;
    bool private _firstItem;
    uint256 private _rng;

    function _open(string memory path, uint256 seed) internal {
        _path = path;
        _firstSection = true;
        _rng = seed;
        VM.writeFile(path, "{");
    }

    function _section(string memory name) internal {
        VM.writeLine(_path, string(abi.encodePacked(_firstSection ? "" : "],", '"', name, '":[')));
        _firstSection = false;
        _firstItem = true;
    }

    function _item(string memory json) internal {
        VM.writeLine(_path, string(abi.encodePacked(_firstItem ? "" : ",", json)));
        _firstItem = false;
    }

    function _close() internal {
        VM.writeLine(_path, _firstSection ? "}" : "]}");
    }

    function _u(uint256 x) internal pure returns (string memory) {
        return string(abi.encodePacked('"', VM.toString(x), '"'));
    }

    function _i(int256 x) internal pure returns (string memory) {
        return string(abi.encodePacked('"', VM.toString(x), '"'));
    }

    function _b(bool x) internal pure returns (string memory) {
        return x ? "true" : "false";
    }

    function _hex(bytes memory x) internal pure returns (string memory) {
        return string(abi.encodePacked('"', VM.toString(x), '"'));
    }

    function _rand() internal returns (uint256) {
        _rng = uint256(keccak256(abi.encode(_rng)));
        return _rng;
    }

    /// @notice A random value of a random bit length in [0, maxBits].
    function _randBits(uint256 maxBits) internal returns (uint256) {
        uint256 bits = _rand() % (maxBits + 1);
        if (bits == 0) return 0;
        return _rand() >> (256 - bits);
    }

    function _pick(uint256[] memory values) internal returns (uint256) {
        return values[_rand() % values.length];
    }
}
