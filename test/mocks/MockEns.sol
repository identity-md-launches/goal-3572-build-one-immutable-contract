// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice ENS registry stand-in: resolver(bytes32) answers whatever was set.
contract MockEnsRegistry {
    mapping(bytes32 => address) private _resolvers;
    bool public revertResolver;

    error RegistryDown();

    function setResolver(bytes32 node, address resolver_) external {
        _resolvers[node] = resolver_;
    }

    /// @notice Makes resolver() itself revert RegistryDown().
    function setRevert(bool on) external {
        revertResolver = on;
    }

    /// @notice The resolver set for `node`, address(0) when none. Reverts RegistryDown() when switched on.
    function resolver(bytes32 node) external view returns (address) {
        if (revertResolver) revert RegistryDown();
        return _resolvers[node];
    }
}

/// @notice ENS resolver stand-in: contenthash(bytes32) answers whatever was set, or misbehaves.
contract MockEnsResolver {
    enum Mode {
        Normal, // returns the stored contenthash
        Revert, // reverts ResolverDown()
        BurnGas, // consumes all gas it is given (INVALID opcode)
        Oversized, // returns a well-formed `bytes` of oversizeLength bytes (0xe3 filled)
        Garbage // returns 3 raw bytes that are not valid ABI for `bytes`
    }

    mapping(bytes32 => bytes) private _hashes;
    Mode public mode;
    uint256 public oversizeLength = 100_000;

    error ResolverDown();

    function setContenthash(bytes32 node, bytes calldata hash) external {
        _hashes[node] = hash;
    }

    function setMode(Mode m) external {
        mode = m;
    }

    function setOversizeLength(uint256 length) external {
        oversizeLength = length;
    }

    /// @notice The stored contenthash for `node` (empty when unset) in Normal mode; see Mode for the others.
    function contenthash(bytes32 node) external view returns (bytes memory) {
        Mode m = mode;
        if (m == Mode.Revert) revert ResolverDown();
        if (m == Mode.BurnGas) {
            assembly {
                invalid()
            }
        }
        if (m == Mode.Oversized) {
            bytes memory big = new bytes(oversizeLength);
            for (uint256 i; i < big.length; i += 32) {
                assembly {
                    mstore(add(add(big, 32), i), not(0))
                }
            }
            return big;
        }
        if (m == Mode.Garbage) {
            assembly {
                mstore(0, shl(232, 0xabcdef))
                return(0, 3)
            }
        }
        return _hashes[node];
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == 0xbc1c58d1; // ERC-165, contenthash
    }
}

/// @notice ENS name helpers for tests.
library EnsNames {
    /// @notice EIP-137 namehash of a dotted name, e.g. "made-by-chat.identitymd.eth". "" gives bytes32(0).
    function namehash(string memory name) internal pure returns (bytes32 node) {
        bytes memory b = bytes(name);
        uint256 end = b.length;
        if (end == 0) return bytes32(0);
        uint256 i = end;
        while (true) {
            uint256 start = i;
            while (start > 0 && b[start - 1] != ".") --start;
            bytes memory label = new bytes(i - start);
            for (uint256 k; k < label.length; ++k) {
                label[k] = b[start + k];
            }
            node = keccak256(abi.encodePacked(node, keccak256(label)));
            if (start == 0) break;
            i = start - 1;
        }
    }

    /// @notice ENSIP-7 contenthash for an IPFS CIDv1 given as raw bytes (0xe3 0x01 ++ cid bytes).
    function ipfsContenthash(bytes memory cidBytes) internal pure returns (bytes memory) {
        return abi.encodePacked(hex"e301", cidBytes);
    }
}
