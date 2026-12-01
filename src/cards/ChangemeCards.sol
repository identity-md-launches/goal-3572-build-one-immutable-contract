// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "./vendor/openzeppelin/token/ERC721/ERC721.sol";
import {Base64} from "./vendor/openzeppelin/utils/Base64.sol";
import {Strings} from "./vendor/openzeppelin/utils/Strings.sol";

abstract contract ChangemeCards is ERC721 {
    struct Card {
        uint256 round;
        uint256 slot;
        string message;
    }

    uint256 private _lastCardId;
    mapping(uint256 tokenId => Card) private _cards;

    constructor() ERC721("changeme", "CHANGE") {}

    /// @dev The caller enforces the message rules and collects payment before minting.
    /// Card data is available during the receiver callback.
    function _mintCard(address sender, uint256 round, uint256 slot, string memory message)
        internal
        returns (uint256 tokenId)
    {
        tokenId = ++_lastCardId;
        _cards[tokenId] = Card(round, slot, message);
        _safeMint(sender, tokenId);
    }

    /// @dev Returns the CID for this round, or an empty string while it has no saved version.
    function _cardCID(uint256 round) internal view virtual returns (string memory);

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        Card storage card = _cards[tokenId];
        string memory round = Strings.toString(card.round);
        string memory message = card.message;
        string memory cid = _cardCID(card.round);
        string memory image =
            bytes(cid).length == 0 ? _cardSVG(round, message) : string.concat("ipfs://", cid, "/cards/", round, ".png");

        bytes memory metadata = abi.encodePacked(
            '{"name":"changeme #',
            Strings.toString(tokenId),
            '","image":"',
            Strings.escapeJSON(image),
            '","attributes":[{"trait_type":"round","value":',
            round,
            '},{"trait_type":"slot","value":',
            Strings.toString(card.slot),
            '},{"trait_type":"message","value":"',
            Strings.escapeJSON(message),
            '"}]}'
        );
        return string.concat("data:application/json;base64,", Base64.encode(metadata));
    }

    function _cardSVG(string memory round, string memory message) internal pure returns (string memory) {
        bytes memory svg = abi.encodePacked(
            '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">',
            '<rect x="16" y="16" width="992" height="992" fill="white" stroke="black" stroke-width="4"/>',
            '<g fill="black" font-family="monospace">',
            '<text x="48" y="100" font-size="48">changeme</text>',
            '<text x="48" y="150" font-size="18">version ',
            round,
            '</text><text x="48" y="244" font-size="18" xml:space="preserve">',
            _escapeSVGText(message),
            "</text></g></svg>"
        );
        return string.concat("data:image/svg+xml;base64,", Base64.encode(svg));
    }

    function _escapeSVGText(string memory message) internal pure returns (bytes memory escaped) {
        bytes memory raw = bytes(message);
        escaped = new bytes(raw.length * 5);
        uint256 size;
        for (uint256 i; i < raw.length; ++i) {
            bytes1 character = raw[i];
            bytes memory entity;
            if (character == "&") {
                entity = "&amp;";
            } else if (character == "<") {
                entity = "&lt;";
            } else if (character == ">") {
                entity = "&gt;";
            } else {
                escaped[size++] = character;
                continue;
            }
            for (uint256 j; j < entity.length; ++j) {
                escaped[size++] = entity[j];
            }
        }
        // Trim the unused part of the worst-case allocation.
        assembly ("memory-safe") {
            mstore(escaped, size)
        }
    }
}
