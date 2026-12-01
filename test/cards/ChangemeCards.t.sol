// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ChangemeCards} from "../../src/cards/ChangemeCards.sol";
import {IERC721Errors} from "../../src/cards/vendor/openzeppelin/interfaces/draft-IERC6093.sol";
import {IERC721Receiver} from "../../src/cards/vendor/openzeppelin/token/ERC721/IERC721Receiver.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes calldata revertData) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function parseJsonUint(string calldata json, string calldata key) external pure returns (uint256);
    function parseJsonString(string calldata json, string calldata key) external pure returns (string memory);
    function contains(string calldata subject, string calldata search) external pure returns (bool);
}

contract ChangemeCardsHarness is ChangemeCards {
    mapping(uint256 round => string) private _cids;

    function mint(address sender, uint256 round, uint256 slot, string calldata message) external returns (uint256) {
        return _mintCard(sender, round, slot, message);
    }

    function setCID(uint256 round, string calldata cid) external {
        _cids[round] = cid;
    }

    function _cardCID(uint256 round) internal view override returns (string memory) {
        return _cids[round];
    }
}

contract CardReceiver is IERC721Receiver {
    address public operator;
    address public from;
    uint256 public id;
    bytes public data;
    string public uri;

    function onERC721Received(address operator_, address from_, uint256 id_, bytes calldata data_)
        external
        returns (bytes4)
    {
        ChangemeCards cards = ChangemeCards(msg.sender);
        require(cards.ownerOf(id_) == address(this), "receiver does not own card");
        operator = operator_;
        from = from_;
        id = id_;
        data = data_;
        uri = cards.tokenURI(id_);
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract RejectingCardReceiver is IERC721Receiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return bytes4(0);
    }
}

contract ChangemeCardsTest {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xa11ce);
    address private constant BOB = address(0xb0b);
    address private constant OPERATOR = address(0xca401);
    string private constant JSON_PREFIX = "data:application/json;base64,";
    string private constant SVG_PREFIX = "data:image/svg+xml;base64,";

    ChangemeCardsHarness private cards;

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    function setUp() public {
        cards = new ChangemeCardsHarness();
    }

    function testCollectionAndInterfaces() public view {
        _assertString(cards.name(), "changeme");
        _assertString(cards.symbol(), "CHANGE");
        require(cards.supportsInterface(0x01ffc9a7), "missing ERC-165");
        require(cards.supportsInterface(0x80ac58cd), "missing ERC-721");
        require(cards.supportsInterface(0x5b5e139f), "missing ERC-721 metadata");
        require(!cards.supportsInterface(0xffffffff), "invalid interface supported");
        require(!cards.supportsInterface(0x2a55205a), "royalty interface supported");
    }

    function testMintUsesSequentialIdsAcrossRoundsAndEmitsTransfer() public {
        VM.expectEmit(true, true, true, false, address(cards));
        emit Transfer(address(0), ALICE, 1);
        require(cards.mint(ALICE, 1, 1, "first") == 1, "first id");
        for (uint256 slot = 2; slot <= 5; ++slot) {
            require(cards.mint(BOB, 1, slot, "more") == slot, "id in first round");
        }
        require(cards.mint(ALICE, 2, 1, "second round") == 6, "id after first round");
        require(cards.ownerOf(1) == ALICE && cards.ownerOf(2) == BOB && cards.ownerOf(6) == ALICE, "owners");
        require(cards.balanceOf(ALICE) == 2 && cards.balanceOf(BOB) == 4, "balances");
    }

    function testTokenApprovalAuthorizesTransferAndClearsOnTransfer() public {
        uint256 id = cards.mint(ALICE, 12, 3, "keep this message");
        string memory originalURI = cards.tokenURI(id);

        VM.prank(BOB);
        VM.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidApprover.selector, BOB));
        cards.approve(OPERATOR, id);

        VM.prank(OPERATOR);
        VM.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, OPERATOR, id));
        cards.transferFrom(ALICE, BOB, id);

        VM.expectEmit(true, true, true, false, address(cards));
        emit Approval(ALICE, OPERATOR, id);
        VM.prank(ALICE);
        cards.approve(OPERATOR, id);
        require(cards.getApproved(id) == OPERATOR, "approval missing");

        VM.expectEmit(true, true, true, false, address(cards));
        emit Transfer(ALICE, BOB, id);
        VM.prank(OPERATOR);
        cards.transferFrom(ALICE, BOB, id);

        require(cards.ownerOf(id) == BOB, "owner after transfer");
        require(cards.balanceOf(ALICE) == 0 && cards.balanceOf(BOB) == 1, "balances after transfer");
        require(cards.getApproved(id) == address(0), "approval retained");
        _assertString(cards.tokenURI(id), originalURI);
    }

    function testOperatorApprovalAndRevocation() public {
        uint256 first = cards.mint(ALICE, 1, 1, "first");
        uint256 second = cards.mint(ALICE, 2, 1, "second");
        VM.expectEmit(true, true, false, true, address(cards));
        emit ApprovalForAll(ALICE, OPERATOR, true);
        VM.prank(ALICE);
        cards.setApprovalForAll(OPERATOR, true);
        require(cards.isApprovedForAll(ALICE, OPERATOR), "operator missing");

        VM.prank(OPERATOR);
        cards.transferFrom(ALICE, BOB, first);
        require(cards.ownerOf(first) == BOB, "operator transfer failed");

        VM.prank(ALICE);
        cards.setApprovalForAll(OPERATOR, false);
        require(!cards.isApprovedForAll(ALICE, OPERATOR), "operator retained");
        VM.prank(OPERATOR);
        VM.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, OPERATOR, second));
        cards.transferFrom(ALICE, BOB, second);
    }

    function testSafeMintReceiverSeesMintedMetadata() public {
        CardReceiver receiver = new CardReceiver();
        VM.prank(ALICE);
        uint256 id = cards.mint(address(receiver), 7, 2, "hello receiver");
        require(receiver.operator() == ALICE, "mint operator");
        require(receiver.from() == address(0), "mint sender");
        require(receiver.id() == id && receiver.data().length == 0, "mint callback args");
        require(cards.ownerOf(id) == address(receiver), "receiver owner");
        _assertAttributes(_decodeDataURI(receiver.uri(), JSON_PREFIX), 7, 2, "hello receiver");
    }

    function testSafeTransferOverloadsDeliverReceiverData() public {
        CardReceiver receiver = new CardReceiver();
        uint256 first = cards.mint(ALICE, 1, 1, "first");
        uint256 second = cards.mint(ALICE, 2, 1, "second");
        VM.prank(ALICE);
        cards.safeTransferFrom(ALICE, address(receiver), first);
        require(receiver.operator() == ALICE && receiver.from() == ALICE, "owner transfer args");
        require(receiver.id() == first && receiver.data().length == 0, "empty callback data");

        VM.prank(ALICE);
        cards.approve(OPERATOR, second);
        VM.prank(OPERATOR);
        cards.safeTransferFrom(ALICE, address(receiver), second, hex"1234");
        require(receiver.operator() == OPERATOR && receiver.from() == ALICE, "approved transfer args");
        require(receiver.id() == second && keccak256(receiver.data()) == keccak256(hex"1234"), "callback data");
        require(cards.balanceOf(address(receiver)) == 2, "receiver balance");
    }

    function testRejectedSafeMintRollsBackCardAndId() public {
        RejectingCardReceiver receiver = new RejectingCardReceiver();
        VM.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(receiver)));
        cards.mint(address(receiver), 1, 1, "rejected");
        require(cards.balanceOf(address(receiver)) == 0, "rejected receiver balance");

        VM.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        cards.tokenURI(1);
        require(cards.mint(ALICE, 2, 2, "accepted") == 1, "rejected mint consumed id");
        _assertAttributes(_metadata(1), 2, 2, "accepted");
    }

    function testSafeTransferRejectsNonReceiverAndPreservesApproval() public {
        uint256 id = cards.mint(ALICE, 1, 1, "hello");
        VM.prank(ALICE);
        cards.approve(OPERATOR, id);
        VM.prank(OPERATOR);
        VM.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(this)));
        cards.safeTransferFrom(ALICE, address(this), id);
        require(cards.ownerOf(id) == ALICE, "owner after rejection");
        require(cards.getApproved(id) == OPERATOR, "approval after rejection");
    }

    function testNonexistentTokensRevert() public {
        cards.mint(ALICE, 1, 1, "hello");
        bytes memory missing = abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 2);
        VM.expectRevert(missing);
        cards.ownerOf(2);
        VM.expectRevert(missing);
        cards.getApproved(2);
        VM.expectRevert(missing);
        cards.tokenURI(2);
    }

    function testFallbackMetadataDecodesToSvgWithExactMessage() public {
        string memory message = "  abcdefghijklmnopqrstuvwxyz 0123456789.,!?- abcdefghijklmnopqrstuvwxyz 012345  ";
        uint256 id = cards.mint(ALICE, 23, 4, message);
        string memory metadata = _metadata(id);
        _assertString(VM.parseJsonString(metadata, ".name"), "changeme #1");
        _assertAttributes(metadata, 23, 4, message);

        string memory svg = _decodeDataURI(VM.parseJsonString(metadata, ".image"), SVG_PREFIX);
        require(VM.contains(svg, '<svg xmlns="http://www.w3.org/2000/svg"'), "missing SVG");
        require(VM.contains(svg, ">version 23</text>"), "missing version");
        require(VM.contains(svg, string.concat('xml:space="preserve">', message, "</text>")), "missing message");
        require(VM.contains(svg, "</svg>"), "incomplete SVG");
    }

    function testMetadataEscapesJsonAndSvgEntities() public {
        string memory message = "hello <world> & \"you\" \\";
        string memory metadata = _metadata(cards.mint(ALICE, 1, 1, message));
        _assertAttributes(metadata, 1, 1, message);
        string memory svg = _decodeDataURI(VM.parseJsonString(metadata, ".image"), SVG_PREFIX);
        require(VM.contains(svg, '>hello &lt;world&gt; &amp; "you" \\</text>'), "SVG text escaping");
    }

    function testRoundCidUpdatesAllCardsForOnlyThatRound() public {
        uint256 first = cards.mint(ALICE, 4, 1, "one");
        uint256 second = cards.mint(BOB, 4, 2, "two");
        uint256 third = cards.mint(ALICE, 14, 1, "three");
        string memory thirdFallback = _image(third);
        require(VM.contains(thirdFallback, SVG_PREFIX), "missing fallback");

        string memory roundFourCID = "bafkreiciwgvw5qc765nowwc5bdm5jyvmhzi4oqw7cjhcfghhorcfn3zyvy";
        cards.setCID(4, roundFourCID);
        string memory roundFourImage = string.concat("ipfs://", roundFourCID, "/cards/4.png");
        _assertString(_image(first), roundFourImage);
        _assertString(_image(second), roundFourImage);
        _assertString(_image(third), thirdFallback);
        _assertAttributes(_metadata(first), 4, 1, "one");
        _assertAttributes(_metadata(second), 4, 2, "two");

        string memory roundFourteenCID = "bafkreif73ibsykwoxkt4nsxig3oa5vtoalodwzmcn7gv3ugcfcpfonmcwi";
        cards.setCID(14, roundFourteenCID);
        string memory roundFourteenImage = string.concat("ipfs://", roundFourteenCID, "/cards/14.png");
        _assertString(_image(third), roundFourteenImage);
        _assertString(_image(first), roundFourImage);

        string memory replacementCID = "bafkreihe75m667i4jb2epunwrv3chqmdl34zvqbunr7z5mb7zxwqrfisr4";
        cards.setCID(4, replacementCID);
        _assertString(_image(first), string.concat("ipfs://", replacementCID, "/cards/4.png"));
        _assertString(_image(third), roundFourteenImage);
        _assertAttributes(_metadata(first), 4, 1, "one");
    }

    function _metadata(uint256 id) private view returns (string memory) {
        return _decodeDataURI(cards.tokenURI(id), JSON_PREFIX);
    }

    function _image(uint256 id) private view returns (string memory) {
        return VM.parseJsonString(_metadata(id), ".image");
    }

    function _assertAttributes(string memory json, uint256 round, uint256 slot, string memory message) private pure {
        _assertString(VM.parseJsonString(json, ".attributes[0].trait_type"), "round");
        _assertString(VM.parseJsonString(json, ".attributes[1].trait_type"), "slot");
        _assertString(VM.parseJsonString(json, ".attributes[2].trait_type"), "message");
        require(VM.parseJsonUint(json, ".attributes[0].value") == round, "round value");
        require(VM.parseJsonUint(json, ".attributes[1].value") == slot, "slot value");
        _assertString(VM.parseJsonString(json, ".attributes[2].value"), message);
    }

    function _assertString(string memory actual, string memory expected) private pure {
        require(keccak256(bytes(actual)) == keccak256(bytes(expected)), "string mismatch");
    }

    function _decodeDataURI(string memory uri, string memory prefix) private pure returns (string memory) {
        bytes memory encoded = bytes(uri);
        bytes memory marker = bytes(prefix);
        require(encoded.length > marker.length && (encoded.length - marker.length) % 4 == 0, "base64 length");
        for (uint256 i; i < marker.length; ++i) {
            require(encoded[i] == marker[i], "data URI prefix");
        }

        uint256 length = (encoded.length - marker.length) / 4 * 3;
        if (encoded[encoded.length - 1] == "=") --length;
        if (encoded[encoded.length - 2] == "=") --length;
        bytes memory decoded = new bytes(length);
        uint256 offset;
        for (uint256 i = marker.length; i < encoded.length; i += 4) {
            uint24 group;
            for (uint256 j; j < 4; ++j) {
                group = (group << 6) | _base64Value(encoded[i + j]);
            }
            decoded[offset++] = bytes1(uint8(group >> 16));
            if (offset < length) decoded[offset++] = bytes1(uint8(group >> 8));
            if (offset < length) decoded[offset++] = bytes1(uint8(group));
        }
        return string(decoded);
    }

    function _base64Value(bytes1 character) private pure returns (uint24) {
        if (character >= "A" && character <= "Z") return uint8(character) - uint8(bytes1("A"));
        if (character >= "a" && character <= "z") return uint8(character) - uint8(bytes1("a")) + 26;
        if (character >= "0" && character <= "9") return uint8(character) - uint8(bytes1("0")) + 52;
        if (character == "+") return 62;
        if (character == "/") return 63;
        require(character == "=", "base64 character");
        return 0;
    }
}
