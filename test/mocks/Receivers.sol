// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Accepts every ERC-721 card and records the last one.
contract CardAccepter {
    uint256 public received;
    address public lastOperator;
    address public lastFrom;
    uint256 public lastTokenId;
    bytes public lastData;
    address public lastToken;

    function onERC721Received(address operator, address from, uint256 tokenId, bytes calldata data)
        external
        returns (bytes4)
    {
        ++received;
        lastToken = msg.sender;
        lastOperator = operator;
        lastFrom = from;
        lastTokenId = tokenId;
        lastData = data;
        return this.onERC721Received.selector; // 0x150b7a02
    }
}

/// @notice Refuses every ERC-721 card: by reverting (default) or by answering the wrong selector.
contract CardRefuser {
    bool public answerWrongSelector;

    error CardsRefused();

    function setAnswerWrongSelector(bool on) external {
        answerWrongSelector = on;
    }

    /// @notice Reverts CardsRefused(), or returns 0xdeadbeef when answerWrongSelector is set.
    function onERC721Received(address, address, uint256, bytes calldata) external view returns (bytes4) {
        if (answerWrongSelector) return 0xdeadbeef;
        revert CardsRefused();
    }
}

/// @notice Calls a stored target with stored calldata from onERC721Received, then accepts the card.
contract CardReentrant {
    address public target;
    bytes public data;
    bool public bubble;
    uint256 public value;

    uint256 public calls;
    bool public lastOk;
    bytes public lastReturn;

    function arm(address target_, bytes calldata data_, bool bubble_) external {
        target = target_;
        data = data_;
        bubble = bubble_;
    }

    /// @notice Re-enters only while armed (target != 0). With `bubble` a failed call reverts with its data;
    ///         otherwise the result is recorded and the card is accepted.
    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (target != address(0)) {
            ++calls;
            (bool ok, bytes memory ret) = target.call(data);
            lastOk = ok;
            lastReturn = ret;
            if (!ok && bubble) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
        return this.onERC721Received.selector;
    }

    /// @notice Lets the receiver act as a wallet: forwards any call (e.g. approve, add) to `to`, bubbling reverts.
    function exec(address to, bytes calldata callData) external returns (bytes memory ret) {
        bool ok;
        (ok, ret) = to.call(callData);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }
}
