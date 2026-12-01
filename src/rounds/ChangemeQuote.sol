// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Calculates the IMD contribution due for a changeme round message.
library ChangemeQuote {
    /// @dev `slotsFilled` is the number of messages already credited in the round.
    ///      A fifth message closes the round; `push` closes it explicitly.
    function due(uint256 price, uint256 collected, uint256 slotsFilled, bool push) internal pure returns (uint256) {
        if (push || slotsFilled >= 4) {
            return price > collected ? price - collected : 0;
        }

        // ceil(price / 5), written this way to avoid overflowing price + 4.
        uint256 quotient = price / 5;
        return price % 5 == 0 ? quotient : quotient + 1;
    }
}
