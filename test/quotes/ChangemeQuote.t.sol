// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ChangemeQuote} from "../../src/rounds/ChangemeQuote.sol";

contract ChangemeQuoteTest {
    function testRoundOnePush() public pure {
        assertEq(ChangemeQuote.due(100, 0, 0, true), 100);
    }

    function testEachOpenSlot() public pure {
        for (uint256 slots; slots < 4; ++slots) {
            assertEq(ChangemeQuote.due(100, 0, slots, false), 20);
        }
    }

    function testFifthSlotPaysShortfallIncludingClosingContribution() public pure {
        assertEq(ChangemeQuote.due(100, 80, 4, false), 20);
        assertEq(ChangemeQuote.due(100, 81, 4, false), 19);
    }

    function testUnevenDivisionRoundsUp() public pure {
        assertEq(ChangemeQuote.due(101, 0, 0, false), 21);
        assertEq(ChangemeQuote.due(102, 0, 0, false), 21);
        assertEq(ChangemeQuote.due(104, 0, 3, false), 21);
    }

    function testPricesBelowFiveBaseUnits() public pure {
        assertEq(ChangemeQuote.due(0, 0, 0, false), 0);
        assertEq(ChangemeQuote.due(1, 0, 0, false), 1);
        assertEq(ChangemeQuote.due(4, 0, 3, false), 1);
    }

    function testPriceIncreaseAndDecreaseUseCurrentPriceAndCredits() public pure {
        assertEq(ChangemeQuote.due(120, 20, 1, true), 100);
        assertEq(ChangemeQuote.due(80, 100, 1, true), 0);
        assertEq(ChangemeQuote.due(120, 100, 1, true), 20);
    }

    function testZeroShortfall() public pure {
        assertEq(ChangemeQuote.due(100, 100, 4, false), 0);
        assertEq(ChangemeQuote.due(100, 101, 0, true), 0);
    }

    function testUint256Boundary() public pure {
        uint256 max = type(uint256).max;
        assertEq(
            ChangemeQuote.due(max, 0, 0, false),
            23158417847463239084714197001737581570653996933128112807891516801582625927987
        );
        assertEq(ChangemeQuote.due(max, 0, 4, false), max);
        assertEq(ChangemeQuote.due(max, max - 1, 0, true), 1);
    }

    function assertEq(uint256 actual, uint256 expected) private pure {
        require(actual == expected, "ChangemeQuote: mismatch");
    }
}
