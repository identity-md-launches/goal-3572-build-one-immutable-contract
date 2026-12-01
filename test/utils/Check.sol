// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Equality helpers that revert with both values, so a failing test shows what it got and wanted.
/// @dev Every helper reverts with a custom error carrying (label, actual, expected). Use `using Check for ...`
///      or call `Check.eq(actual, expected, "label")` directly. All are internal and pure.
library Check {
    error UintMismatch(string label, uint256 actual, uint256 expected);
    error IntMismatch(string label, int256 actual, int256 expected);
    error AddressMismatch(string label, address actual, address expected);
    error Bytes32Mismatch(string label, bytes32 actual, bytes32 expected);
    error Bytes4Mismatch(string label, bytes4 actual, bytes4 expected);
    error BoolMismatch(string label, bool actual, bool expected);
    error StringMismatch(string label, string actual, string expected);
    error BytesMismatch(string label, bytes actual, bytes expected);
    error NotTrue(string label);
    error NotContains(string label, string subject, string search);

    function eq(uint256 actual, uint256 expected, string memory label) internal pure {
        if (actual != expected) revert UintMismatch(label, actual, expected);
    }

    function eq(uint256 actual, uint256 expected) internal pure {
        eq(actual, expected, "");
    }

    function eq(int256 actual, int256 expected, string memory label) internal pure {
        if (actual != expected) revert IntMismatch(label, actual, expected);
    }

    function eq(int256 actual, int256 expected) internal pure {
        eq(actual, expected, "");
    }

    function eq(address actual, address expected, string memory label) internal pure {
        if (actual != expected) revert AddressMismatch(label, actual, expected);
    }

    function eq(address actual, address expected) internal pure {
        eq(actual, expected, "");
    }

    function eq(bytes32 actual, bytes32 expected, string memory label) internal pure {
        if (actual != expected) revert Bytes32Mismatch(label, actual, expected);
    }

    function eq(bytes32 actual, bytes32 expected) internal pure {
        eq(actual, expected, "");
    }

    function eq4(bytes4 actual, bytes4 expected, string memory label) internal pure {
        _eq4(actual, expected, label);
    }

    function eq4(bytes4 actual, bytes4 expected) internal pure {
        _eq4(actual, expected, "");
    }

    function _eq4(bytes4 actual, bytes4 expected, string memory label) private pure {
        if (actual != expected) revert Bytes4Mismatch(label, actual, expected);
    }

    function eq(bool actual, bool expected, string memory label) internal pure {
        if (actual != expected) revert BoolMismatch(label, actual, expected);
    }

    function eq(bool actual, bool expected) internal pure {
        eq(actual, expected, "");
    }

    function eq(string memory actual, string memory expected, string memory label) internal pure {
        if (keccak256(bytes(actual)) != keccak256(bytes(expected))) revert StringMismatch(label, actual, expected);
    }

    function eq(string memory actual, string memory expected) internal pure {
        eq(actual, expected, "");
    }

    function eq(bytes memory actual, bytes memory expected, string memory label) internal pure {
        if (keccak256(actual) != keccak256(expected)) revert BytesMismatch(label, actual, expected);
    }

    function eq(bytes memory actual, bytes memory expected) internal pure {
        eq(actual, expected, "");
    }

    function isTrue(bool condition, string memory label) internal pure {
        if (!condition) revert NotTrue(label);
    }

    /// @dev bytes4 has its own name: bytes4 converts to bytes32 implicitly, so an `eq` overload would be ambiguous.

    /// @notice Reverts NotContains unless `search` occurs in `subject` (the empty string always occurs).
    function contains(string memory subject, string memory search, string memory label) internal pure {
        if (!has(subject, search)) revert NotContains(label, subject, search);
    }

    /// @notice True when `search` occurs in `subject`.
    function has(string memory subject, string memory search) internal pure returns (bool) {
        bytes memory s = bytes(subject);
        bytes memory n = bytes(search);
        if (n.length == 0) return true;
        if (n.length > s.length) return false;
        for (uint256 i; i <= s.length - n.length; ++i) {
            uint256 j;
            while (j < n.length && s[i + j] == n[j]) ++j;
            if (j == n.length) return true;
        }
        return false;
    }
}
