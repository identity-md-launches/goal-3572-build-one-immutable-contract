// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Extracts and renders the CID of changeme's version kept in ENS.
library ChangemeVersion {
    bytes32 internal constant NODE = 0xc6b13660620ed6a877c2494c7be2cdfdd507666f344d3c004656e51cb7fe5fc8;
    address internal constant REGISTRY = 0x00000000000C2E074eC69A0dFb2997BA6C7d2e1e;
    bytes private constant ALPHABET = "abcdefghijklmnopqrstuvwxyz234567";

    bytes4 private constant RESOLVER = bytes4(keccak256("resolver(bytes32)"));
    bytes4 private constant CONTENTHASH = bytes4(keccak256("contenthash(bytes32)"));

    /// @return ok True only for an IPFS CIDv1 contenthash with sha2-256/32.
    /// @return cidBytes The multicodec, multihash and digest (36 bytes).
    function cid(bytes memory contenthash) internal pure returns (bool ok, bytes memory cidBytes) {
        if (contenthash.length != 38) return (false, cidBytes);
        if (uint8(contenthash[0]) != 0xe3 || uint8(contenthash[1]) != 0x01) return (false, cidBytes);
        if (uint8(contenthash[2]) != 0x01) return (false, cidBytes);
        uint8 codec = uint8(contenthash[3]);
        if (codec != 0x70 && codec != 0x55) return (false, cidBytes);
        if (uint8(contenthash[4]) != 0x12 || uint8(contenthash[5]) != 0x20) return (false, cidBytes);
        cidBytes = new bytes(36);
        for (uint256 i; i < 36; ++i) cidBytes[i] = contenthash[i + 2];
        return (true, cidBytes);
    }

    /// @notice Render a 36-byte CID as a lowercase, unpadded CIDv1 string.
    /// @dev Reverts with an invalid-length argument; callers should use cid() to validate contenthash.
    function text(bytes memory cidBytes) internal pure returns (string memory rendered) {
        require(cidBytes.length == 36, "ChangemeVersion: CID length");
        bytes memory out = new bytes(59);
        out[0] = "b";
        for (uint256 i; i < 58; ++i) {
            uint256 bit = i * 5;
            uint256 byteAt = bit / 8;
            uint256 word = uint256(uint8(cidBytes[byteAt])) << 8;
            if (byteAt + 1 < 36) word |= uint8(cidBytes[byteAt + 1]);
            uint256 shift = 16 - (bit % 8) - 5;
            out[i + 1] = ALPHABET[(word >> shift) & 31];
        }
        return string(out);
    }

    /// @notice Read ENS contenthash without reverting or allocating resolver returndata.
    /// @dev At most 32 + 160 bytes are forwarded/copied by the two calls. Thus the
    ///      caller's gas is bounded by fixed local work plus two EVM calls capped by
    ///      gasEach (subject to EIP-150's normal available-gas cap).
    function lookup(address registry, bytes32 node, uint256 gasEach)
        internal
        view
        returns (bool ok, bytes memory contenthash)
    {
        uint256 out;
        uint256 length;
        address resolver;
        uint256 resolverSelector = uint32(RESOLVER);
        uint256 contenthashSelector = uint32(CONTENTHASH);
        assembly {
            let ptr := mload(0x40)
            mstore(ptr, shl(224, resolverSelector))
            mstore(add(ptr, 4), node)
            out := add(ptr, 64)
            let success := staticcall(gasEach, registry, ptr, 36, out, 32)
            if and(success, eq(returndatasize(), 32)) {
                resolver := and(mload(out), 0xffffffffffffffffffffffffffffffffffffffff)
            }
        }
        if (resolver.code.length == 0) return (false, contenthash);

        assembly {
            let ptr := sub(out, 64)
            mstore(ptr, shl(224, contenthashSelector))
            mstore(add(ptr, 4), node)
            let success := staticcall(gasEach, resolver, ptr, 36, out, 160)
            let returned := returndatasize()
            if and(success, and(lt(returned, 161), iszero(lt(returned, 64)))) {
                // ABI encoding must be one dynamic value at the canonical offset.
                if eq(mload(out), 32) {
                    let size := mload(add(out, 32))
                    if and(lt(size, 65), iszero(gt(size, sub(returned, 64)))) {
                        length := size
                    }
                }
            }
            // Keep the scratch area out of the next Solidity allocation.
            mstore(0x40, add(ptr, 224))
        }
        if (length == 0) {
            // Empty contenthash is valid ABI, but a failed decode also has length zero.
            // Re-check the canonical empty encoding so malformed responses remain false.
            bool valid;
            assembly {
                valid := and(eq(mload(out), 32), and(eq(mload(add(out, 32)), 0), iszero(lt(returndatasize(), 64))))
            }
            if (!valid) return (false, contenthash);
        }
        contenthash = new bytes(length);
        assembly {
            // The resolver returndata is still available after the allocation.
            returndatacopy(add(contenthash, 32), 64, length)
        }
        return (true, contenthash);
    }
}
