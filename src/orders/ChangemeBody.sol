// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ChangemeProof} from "./ChangemeProof.sol";

/// @notice Encodes the compact JSON input for Intake website orders.
library ChangemeBody {
    error InvalidObjective();
    error InvalidParentJobId();

    function open(string memory objective) internal pure returns (bytes memory) {
        _validate(bytes(objective));
        return abi.encodePacked('{"objective":"', objective, '","skill":"build-website","ipfs":"made-by-chat"}');
    }

    function next(bytes memory parentJobId, string memory objective) internal pure returns (bytes memory) {
        if (!ChangemeProof.isJobId(parentJobId)) revert InvalidParentJobId();
        _validate(bytes(objective));
        return abi.encodePacked('{"parentJobId":"', parentJobId, '","objective":"', objective, '","ipfs":true}');
    }

    function _validate(bytes memory objective) private pure {
        for (uint256 i; i < objective.length; ++i) {
            bytes1 c = objective[i];
            if (c < 0x20 || c == '"' || c == "\\" || c == 0x7f) revert InvalidObjective();
        }
    }
}
