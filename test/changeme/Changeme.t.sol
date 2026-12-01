// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Changeme} from "../../src/Changeme.sol";
import {ChangemeBody} from "../../src/orders/ChangemeBody.sol";
import {ChangemeObjective} from "../../src/orders/ChangemeObjective.sol";
import {ChangemeProof} from "../../src/orders/ChangemeProof.sol";
import {ChangemeVersion} from "../../src/versions/ChangemeVersion.sol";
import {MockIMD} from "../mocks/MockIMD.sol";
import {MockIntake} from "../mocks/MockIntake.sol";
import {MockEnsRegistry, MockEnsResolver, EnsNames} from "../mocks/MockEns.sol";
import {CardReentrant} from "../mocks/Receivers.sol";
import {WithVm, Vm} from "../utils/Vm.sol";
import {Check} from "../utils/Check.sol";

contract ChangemeTest is WithVm {
    address internal constant IMD_AT = 0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7;
    address internal constant INTAKE_AT = 0xa43e6F75ee006411F79Ac1C84120606C2330DE82;
    bytes32 internal constant OPEN = bytes32("job.open@job-1");
    bytes32 internal constant CONT = bytes32("job.continue@job-1");
    uint256 internal constant P_OPEN = 1e18 + 3; // ceil(P_OPEN / 5) = 2e17 + 1
    uint256 internal constant P_CONT = 2e18;
    bytes internal constant ID = "83037b2a-00ec-4f10-9019-d80d9ac76f6d";
    bytes internal constant ID2 = "11111111-2222-4333-8444-555555555555";
    bytes internal constant PROOF = '{"jobId":"83037b2a-00ec-4f10-9019-d80d9ac76f6d","state":"completed"}';
    bytes internal constant CH_ONE = hex"e3010170122029f2d17be6139079dc48696d1f582a8530eb9805b561eda517e22a892c7e3f1f";
    bytes internal constant CH_TWO = hex"e301017012204638ef2e557a955d342f6a7b9a1f1bfc2f8a96f1f32b0c484a41778182bf9c5c";
    string internal constant ONE = "bafybeibj6lixxzqtsb45ysdjnupvqkufgdvzqbnvmhw2kf7cfkesy7r7d4";
    string internal constant TWO = "bafybeicghdxs4vl2svotil3kponb6g74f6fjn4ptfmgeqssbo6ayfp44lq";

    event GasUsed(string callback, uint256 gasUsed);

    Changeme internal c;
    MockIMD internal imd = MockIMD(IMD_AT);
    MockIntake internal intake = MockIntake(INTAKE_AT);
    MockEnsRegistry internal registry = MockEnsRegistry(ChangemeVersion.REGISTRY);
    MockEnsResolver internal resolver;
    uint256 internal _n;

    function setUp() public {
        vm.etch(IMD_AT, address(new MockIMD()).code);
        vm.etch(INTAKE_AT, address(new MockIntake()).code);
        vm.etch(ChangemeVersion.REGISTRY, address(new MockEnsRegistry()).code);
        resolver = new MockEnsResolver();
        registry.setResolver(ChangemeVersion.NODE, address(resolver));
        intake.setPrice(OPEN, IMD_AT, P_OPEN);
        intake.setPrice(CONT, IMD_AT, P_CONT);
        vm.warp(1_000_000);
        c = new Changeme();
    }

    // ------------------------------------------------------------------ helpers

    function _user() internal returns (address u) {
        u = address(uint160(0xA0000 + ++_n));
        imd.mint(u, 1000e18);
        vm.prank(u);
        imd.approve(address(c), type(uint256).max);
    }

    function _addAs(address u, string memory text, bool push, bytes memory proof) internal returns (uint256) {
        vm.prank(u);
        return c.add(text, push, proof);
    }

    function _text(uint256 i) internal pure returns (string memory) {
        return string(abi.encodePacked("wish ", bytes1(uint8(97 + (i % 26)))));
    }

    /// @dev Adds `k` messages from fresh wallets; the last one carries `proof`.
    function _fill(uint256 k, bytes memory proof) internal {
        for (uint256 i; i < k; ++i) {
            _addAs(_user(), _text(i), false, i + 1 == k ? proof : bytes(""));
        }
    }

    function _buildRound1() internal returns (bytes32 id) {
        _fill(5, "");
        id = intake.lastRequestId();
        intake.complete(id, keccak256(PROOF), "ipfs://result");
    }

    function _bal(address a) internal view returns (uint256) {
        return imd.balanceOf(a);
    }

    function _state() internal view returns (uint256) {
        return uint256(c.state());
    }

    function _image(uint256 tokenId) internal view returns (string memory json) {
        string memory u = c.tokenURI(tokenId);
        bytes memory b = bytes(u);
        bytes memory prefix = "data:application/json;base64,";
        bytes memory payload = new bytes(b.length - prefix.length);
        for (uint256 i; i < payload.length; ++i) payload[i] = b[i + prefix.length];
        json = string(_b64(payload));
    }

    function _b64(bytes memory s) internal pure returns (bytes memory out) {
        uint256 pad = s.length > 0 && s[s.length - 1] == "=" ? (s.length > 1 && s[s.length - 2] == "=" ? 2 : 1) : 0;
        out = new bytes((s.length / 4) * 3 - pad);
        uint256 o;
        for (uint256 i; i < s.length; i += 4) {
            uint256 v;
            for (uint256 j; j < 4; ++j) v = (v << 6) | _v(s[i + j]);
            for (uint256 j; j < 3 && o < out.length; ++j) out[o++] = bytes1(uint8(v >> (16 - 8 * j)));
        }
    }

    function _v(bytes1 ch) private pure returns (uint256) {
        uint8 x = uint8(ch);
        if (x >= 65 && x <= 90) return x - 65;
        if (x >= 97 && x <= 122) return x - 71;
        if (x >= 48 && x <= 57) return x + 4;
        if (ch == "+") return 62;
        if (ch == "/") return 63;
        return 0;
    }

    function _msgs(uint256 r) internal view returns (string[] memory) {
        return c.messages(r);
    }

    // ------------------------------------------------------------------ identity

    function test_Identity_NameSymbolConstantsNoArgs() public view {
        Check.eq(c.name(), "changeme", "name");
        Check.eq(c.symbol(), "CHANGE", "symbol");
        Check.eq(c.IMD(), IMD_AT, "IMD");
        Check.eq(c.INTAKE(), INTAKE_AT, "Intake");
        Check.eq(c.OPEN(), OPEN, "open action");
        Check.eq(c.CONTINUE(), CONT, "continue action");
        Check.isTrue(c.supportsInterface(0x80ac58cd), "ERC-721");
        Check.isTrue(c.supportsInterface(0x5b5e139f), "metadata");
    }

    function test_Constructor_CallsNothing() public {
        // Deploys with no code at IMD, Intake or the ENS registry: the constructor makes no call.
        vm.etch(IMD_AT, "");
        vm.etch(INTAKE_AT, "");
        vm.etch(ChangemeVersion.REGISTRY, "");
        Changeme fresh = new Changeme();
        Check.eq(fresh.round(), 1, "round");
        Check.eq(uint256(fresh.state()), 0, "collecting");
    }

    function test_InitialState() public view {
        Check.eq(c.round(), 1, "round");
        Check.eq(_state(), 0, "collecting");
        Check.eq(c.action(), OPEN, "action");
        Check.eq(c.price(), P_OPEN, "price");
        Check.eq(c.due(false), P_OPEN / 5 + 1, "due");
        Check.eq(c.due(true), P_OPEN, "due push");
        Check.eq(c.lastBuiltRound(), 0, "last built");
        Check.isTrue(!c.proofNeeded(), "no proof needed");
    }

    function test_NoEth() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(c).call{value: 1}("");
        Check.isTrue(!ok, "accepted ETH");
    }

    // ------------------------------------------------------------------ text rules

    function test_Text_AcceptsWholeAlphabet() public {
        _addAs(_user(), "abcdefghijklmnopqrstuvwxyz 0123456789 .,!?-", false, "");
        Check.eq(_msgs(1)[0], "abcdefghijklmnopqrstuvwxyz 0123456789 .,!?-", "message");
    }

    function test_Text_RejectsEmpty() public {
        address u = _user();
        vm.expectRevert(Changeme.BadText.selector);
        _addAs(u, "", false, "");
    }

    function test_Text_Accepts80RejectsOver80() public {
        address u = _user();
        bytes memory t = new bytes(81);
        for (uint256 i; i < 81; ++i) t[i] = "a";
        vm.expectRevert(Changeme.BadText.selector);
        _addAs(u, string(t), false, "");
        assembly {
            mstore(t, 80)
        }
        _addAs(u, string(t), false, "");
        Check.eq(bytes(_msgs(1)[0]).length, 80, "80 bytes");
    }

    function test_Text_RejectsEveryOtherByte() public {
        address u = _user();
        bytes memory ok = "abcdefghijklmnopqrstuvwxyz0123456789 .,!?-";
        for (uint256 b; b < 256; ++b) {
            bool allowed;
            for (uint256 j; j < ok.length; ++j) if (uint8(ok[j]) == b) allowed = true;
            if (allowed) continue;
            vm.expectRevert(Changeme.BadText.selector);
            _addAs(u, string(abi.encodePacked("ok", bytes1(uint8(b)))), false, "");
        }
    }

    // ------------------------------------------------------------------ add

    function test_Add_PullsCeilFifthAndMintsCard() public {
        address u = _user();
        uint256 before = _bal(u);
        uint256 id = _addAs(u, "make it blue", false, "");
        Check.eq(before - _bal(u), P_OPEN / 5 + 1, "pulled ceil(price/5)");
        Check.eq(_bal(address(c)), P_OPEN / 5 + 1, "held");
        Check.eq(c.collected(), P_OPEN / 5 + 1, "collected");
        Check.eq(id, 1, "token id");
        Check.eq(c.ownerOf(1), u, "owner");
        Check.isTrue(c.wrote(u), "wrote");
        Check.eq(c.senders(1)[0], u, "sender");
        Check.eq(_msgs(1)[0], "make it blue", "message");
    }

    function test_Add_CardMetadataRoundSlotMessage() public {
        _addAs(_user(), "first", false, "");
        _addAs(_user(), "second wish!", false, "");
        string memory json = _image(2);
        Check.contains(json, '"name":"changeme #2"', "name");
        Check.contains(json, '{"trait_type":"round","value":1}', "round");
        Check.contains(json, '{"trait_type":"slot","value":2}', "slot");
        Check.contains(json, '{"trait_type":"message","value":"second wish!"}', "message");
        Check.contains(json, '"image":"data:image/svg+xml;base64,', "svg image");
    }

    function test_Add_OneMessagePerWalletPerRound() public {
        address u = _user();
        _addAs(u, "one", false, "");
        vm.expectRevert(abi.encodeWithSelector(Changeme.AlreadyWrote.selector, u, uint256(1)));
        _addAs(u, "two", false, "");
        _fill(4, "");
        intake.complete(intake.lastRequestId(), keccak256(PROOF), "u");
        Check.isTrue(!c.wrote(u), "fresh round");
        _addAs(u, "again next round", false, PROOF);
        Check.eq(c.senders(2)[0], u, "round 2 sender");
    }

    function test_Add_PriceZeroReverts() public {
        intake.setPrice(OPEN, IMD_AT, 0);
        address u = _user();
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotSold.selector, OPEN));
        _addAs(u, "hello", false, "");
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotSold.selector, OPEN));
        c.price();
    }

    function test_Add_PriceReadAtEachCall() public {
        _fill(2, "");
        intake.setPrice(OPEN, IMD_AT, 3e18);
        address u = _user();
        uint256 before = _bal(u);
        _addAs(u, "third", false, "");
        Check.eq(before - _bal(u), 6e17, "ceil(new price / 5)");
        _addAs(_user(), "fourth", false, "");
        uint256 have = c.collected();
        address last = _user();
        before = _bal(last);
        _addAs(last, "fifth", false, "");
        Check.eq(before - _bal(last), 3e18 - have, "fifth pays what is missing");
        Check.eq(intake.lastRequest().amount, 3e18, "ordered at the price of the call");
        Check.eq(c.collected(), 0, "nothing left");
    }

    function test_Add_FifthOrdersOpenWithExactApproval() public {
        _fill(4, "");
        Check.eq(intake.requestCount(), 0, "no order before the fifth");
        vm.recordLogs();
        _fill(1, "");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool approved;
        bytes32 approvalTopic = keccak256("Approval(address,address,uint256)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == IMD_AT && logs[i].topics[0] == approvalTopic && logs[i].topics[1] == bytes32(uint256(uint160(address(c))))) {
                Check.eq(address(uint160(uint256(logs[i].topics[2]))), INTAKE_AT, "spender");
                Check.eq(abi.decode(logs[i].data, (uint256)), P_OPEN, "approved exactly the price");
                approved = true;
            }
        }
        Check.isTrue(approved, "approval");
        Check.eq(imd.allowance(address(c), INTAKE_AT), 0, "allowance used up");
        MockIntake.Request memory r = intake.lastRequest();
        Check.eq(r.caller, address(c), "caller");
        Check.eq(r.action, OPEN, "action");
        Check.eq(r.target, address(c), "callback target");
        Check.eq4(r.selector, Changeme.onResult.selector, "onResult selector");
        Check.eq4(r.onFailure, Changeme.onFailure.selector, "onFailure selector");
        Check.eq(r.asset, IMD_AT, "asset");
        Check.eq(r.amount, P_OPEN, "amount");
        Check.eq(r.body, ChangemeBody.open(ChangemeObjective.render(1, _msgs(1))), "open body");
        Check.contains(string(r.body), "[wish a] [wish b] [wish c] [wish d] [wish a]", "messages in body");
        Check.eq(_state(), 1, "building");
        Check.eq(c.requestId(), intake.lastRequestId(), "request id");
        Check.eq(c.orderedAt(), block.timestamp, "ordered at");
        Check.eq(c.collected(), 0, "the fifth paid exactly what was missing");
    }

    function test_Add_PushOrdersAndPullsAllMissing() public {
        _fill(2, "");
        address u = _user();
        uint256 have = c.collected();
        uint256 before = _bal(u);
        Check.eq(c.due(true), P_OPEN - have, "due(push)");
        _addAs(u, "build now", true, "");
        Check.eq(before - _bal(u), P_OPEN - have, "push pulled the rest");
        Check.eq(intake.requestCount(), 1, "ordered");
        Check.eq(_msgs(1).length, 3, "three messages");
        Check.eq(_state(), 1, "building");
    }

    function test_Add_OnlyWhileCollecting() public {
        _fill(5, "");
        address u = _user();
        vm.expectRevert(Changeme.NotCollecting.selector);
        _addAs(u, "late", false, "");
        intake.fail(intake.lastRequestId(), 3, "boom");
        vm.expectRevert(Changeme.NotCollecting.selector);
        _addAs(u, "late", false, "");
    }

    function test_Add_SurplusCarriesOver() public {
        _fill(4, "");
        uint256 have = c.collected(); // 4 * (2e17 + 1)
        intake.setPrice(OPEN, IMD_AT, 5e17);
        address u = _user();
        uint256 before = _bal(u);
        _addAs(u, "cheap fifth", false, "");
        Check.eq(before - _bal(u), 0, "nothing due");
        Check.eq(c.collected(), have - 5e17, "surplus carried");
        intake.complete(intake.lastRequestId(), keccak256(PROOF), "u");
        _addAs(_user(), "round two", false, PROOF);
        Check.eq(c.collected(), have - 5e17 + P_CONT / 5, "surplus plus new");
    }

    function test_Add_UnderfundedTokenReverts() public {
        imd.setTransferFromMode(MockIMD.TransferFromMode.Fee, 100);
        _fill(4, "");
        address u = _user();
        vm.expectRevert();
        _addAs(u, "fifth", false, "");
        Check.eq(_msgs(1).length, 4, "nothing changed");
    }

    function test_Add_TokenFailureReverts() public {
        address u = _user();
        imd.setTransferFromMode(MockIMD.TransferFromMode.ReturnFalse, 0);
        vm.expectRevert(Changeme.TokenCallFailed.selector);
        _addAs(u, "hello", false, "");
        imd.setTransferFromMode(MockIMD.TransferFromMode.Revert, 0);
        vm.expectRevert(Changeme.TokenCallFailed.selector);
        _addAs(u, "hello", false, "");
    }

    function test_Add_MintsLastAndBlocksReentry() public {
        CardReentrant w = new CardReentrant();
        imd.mint(address(w), 10e18);
        w.exec(IMD_AT, abi.encodeCall(MockIMD.approve, (address(c), type(uint256).max)));
        w.arm(address(c), abi.encodeCall(Changeme.add, ("again", true, bytes(""))), false);
        w.exec(address(c), abi.encodeCall(Changeme.add, ("hello", false, bytes(""))));
        Check.eq(w.calls(), 1, "hook ran");
        Check.isTrue(!w.lastOk(), "reentry refused");
        Check.eq(w.lastReturn(), abi.encodeWithSelector(Changeme.Reentrancy.selector), "Reentrancy()");
        Check.eq(_msgs(1).length, 1, "one message");
        Check.eq(c.ownerOf(1), address(w), "card");
        // Card data and payment are in place when the hook runs: the mint is the last step.
        CardReentrant w2 = new CardReentrant();
        imd.mint(address(w2), 10e18);
        w2.exec(IMD_AT, abi.encodeCall(MockIMD.approve, (address(c), type(uint256).max)));
        w2.arm(address(c), abi.encodeCall(Changeme.save, ()), true);
        vm.expectRevert(Changeme.Reentrancy.selector);
        w2.exec(address(c), abi.encodeCall(Changeme.add, ("x", false, bytes(""))));
        Check.eq(_msgs(1).length, 1, "bubbled revert undid the add");
    }

    function test_Order_IntakeReentryBlocked() public {
        _fill(4, "");
        intake.setReenter(true, abi.encodeCall(Changeme.save, ()), true);
        address u = _user();
        vm.expectRevert(Changeme.Reentrancy.selector);
        _addAs(u, "fifth", false, "");
    }

    // ------------------------------------------------------------------ actions and proof

    function test_Action_ContinueAfterSuccess() public {
        _buildRound1();
        Check.eq(c.round(), 2, "round 2");
        Check.eq(c.action(), CONT, "continue");
        Check.eq(c.price(), P_CONT, "continue price");
        address u = _user();
        uint256 before = _bal(u);
        _addAs(u, "round two", false, "");
        Check.eq(before - _bal(u), P_CONT / 5, "pulls continue price / 5");
    }

    function test_Proof_RequiredForOrderingAdd() public {
        _buildRound1();
        Check.isTrue(c.proofNeeded(), "proof needed");
        _fill(4, ""); // adds that do not order need no proof
        address u = _user();
        vm.expectRevert(Changeme.BadProof.selector);
        _addAs(u, "fifth", false, "");
        vm.expectRevert(Changeme.BadProof.selector);
        _addAs(u, "fifth", false, '{"jobId":"11111111-2222-4333-8444-555555555555"}');
        _addAs(u, "fifth", false, PROOF);
        Check.isTrue(!c.proofNeeded(), "read");
        Check.eq(c.parent(), ID, "parent stored");
        MockIntake.Request memory r = intake.lastRequest();
        Check.eq(r.action, CONT, "continue");
        Check.eq(r.amount, P_CONT, "amount");
        Check.eq(r.body, ChangemeBody.next(ID, ChangemeObjective.render(2, _msgs(2))), "next body");
        Check.eq(r.body, c.nextBody(""), "nextBody while building");
    }

    function test_Views_NextBodyWithProof() public {
        _buildRound1();
        _fill(2, "");
        Check.eq(c.nextBody(PROOF), ChangemeBody.next(ID, ChangemeObjective.render(2, _msgs(2))), "with proof");
        vm.expectRevert(Changeme.BadProof.selector);
        c.nextBody("");
    }

    function test_Proof_StoredParentReusedWithoutNewResult() public {
        _buildRound1();
        _fill(5, PROOF);
        intake.fail(intake.lastRequestId(), 1, "x");
        vm.warp(block.timestamp + 1 days);
        c.skip();
        Check.isTrue(!c.proofNeeded(), "no new result");
        _fill(5, "");
        Check.eq(intake.lastRequest().body, ChangemeBody.next(ID, ChangemeObjective.render(3, _msgs(3))), "same parent");
    }

    function test_Views_NextBodyMatchesOpenOrder() public {
        _fill(3, "");
        Check.eq(c.nextBody(""), ChangemeBody.open(ChangemeObjective.render(1, _msgs(1))), "nextBody while collecting");
        _addAs(_user(), "push it", true, "");
        Check.eq(c.nextBody(""), intake.lastRequest().body, "nextBody while building");
    }

    // ------------------------------------------------------------------ callbacks

    function test_OnResult_StoresAndEmits() public {
        _fill(5, "");
        bytes32 id = intake.lastRequestId();
        vm.expectEmit(address(c));
        emit Changeme.Built(1, id, keccak256(PROOF), "ipfs://result");
        Check.isTrue(intake.complete(id, keccak256(PROOF), "ipfs://result"), "delivered");
        Check.eq(c.resultHash(), keccak256(PROOF), "hash");
        Check.eq(c.uri(), "ipfs://result", "uri");
        Check.eq(c.lastBuiltRound(), 1, "last built");
        Check.eq(c.round(), 2, "next round");
        Check.eq(_state(), 0, "collecting");
    }

    function test_OnResult_CutsUriAt128() public {
        _fill(5, "");
        bytes memory long = new bytes(300);
        for (uint256 i; i < 300; ++i) long[i] = bytes1(uint8(97 + (i % 26)));
        Check.isTrue(intake.complete(intake.lastRequestId(), keccak256(PROOF), string(long)), "delivered");
        Check.eq(bytes(c.uri()).length, 128, "cut");
        Check.eq(uint8(bytes(c.uri())[127]), uint8(long[127]), "prefix");
    }

    function test_OnFailure_StoresAndEmits() public {
        _fill(5, "");
        bytes32 id = intake.lastRequestId();
        vm.warp(block.timestamp + 100);
        vm.expectEmit(address(c));
        emit Changeme.BuildFailed(1, id, 7, "why", 0, 0, "");
        Check.isTrue(intake.fail(id, 7, "why"), "delivered");
        Check.eq(_state(), 2, "failed");
        Check.eq(c.failedAt(), block.timestamp, "failed at");
        (uint8 status, bytes32 reason,,) = c.failure();
        Check.eq(uint256(status), 7, "status");
        Check.eq(reason, bytes32("why"), "reason");
        Check.eq(c.round(), 1, "same round");
    }

    function test_Callbacks_IntakeOnly() public {
        _fill(5, "");
        bytes32 id = intake.lastRequestId();
        vm.expectRevert(Changeme.NotIntake.selector);
        c.onResult(id, keccak256(PROOF), "x");
        vm.expectRevert(Changeme.NotIntake.selector);
        c.onFailure(id, 1, "x", 0, 0, "");
    }

    function test_Callbacks_PendingIdOnly() public {
        _fill(5, "");
        bytes32 wrong = keccak256("wrong");
        bool ok = intake.deliverRaw(wrong, address(c), abi.encodeCall(Changeme.onResult, (wrong, bytes32(0), "x")));
        Check.isTrue(!ok, "unknown id refused");
        Check.eq(intake.delivery(wrong).returnData, abi.encodeWithSelector(Changeme.UnknownRequest.selector, wrong), "error");
        ok = intake.deliverRaw(wrong, address(c), abi.encodeCall(Changeme.onFailure, (wrong, 1, "x", 0, 0, "")));
        Check.isTrue(!ok, "unknown failure refused");
        Check.eq(_state(), 1, "still building");
    }

    function test_Callbacks_Once() public {
        _fill(5, "");
        bytes32 id = intake.lastRequestId();
        Check.isTrue(intake.fail(id, 1, "x"), "first");
        Check.isTrue(!intake.complete(id, keccak256(PROOF), "u"), "second refused");
        Check.isTrue(!intake.fail(id, 1, "x"), "third refused");
        Check.eq(_state(), 2, "still failed");
    }

    function test_Callbacks_GasUnder200kWith128ByteUri() public {
        bytes memory u128 = new bytes(128);
        for (uint256 i; i < 128; ++i) u128[i] = "a";
        _fill(5, "");
        bytes32 id = intake.lastRequestId();
        Check.isTrue(intake.complete(id, keccak256(PROOF), string(u128)), "onResult delivered");
        uint256 g = intake.delivery(id).gasUsed;
        emit GasUsed("onResult, fresh storage, 128-byte uri", g);
        Check.isTrue(g < 200_000, "onResult under 200k");

        _fill(5, PROOF);
        id = intake.lastRequestId();
        bytes memory data = abi.encodeCall(Changeme.onFailure, (id, uint8(9), bytes32("reason"), uint16(1), uint16(2), u128));
        Check.isTrue(intake.deliverRaw(id, address(c), data), "onFailure delivered");
        g = intake.delivery(id).gasUsed;
        emit GasUsed("onFailure, 128-byte detail", g);
        Check.isTrue(g < 200_000, "onFailure under 200k");

        // A retry, then a second onResult rewriting the stored uri.
        vm.prank(_user());
        c.retry("");
        id = intake.lastRequestId();
        Check.isTrue(intake.complete(id, keccak256("other"), string(u128)), "second onResult delivered");
        g = intake.delivery(id).gasUsed;
        emit GasUsed("onResult, rewrite, 128-byte uri", g);
        Check.isTrue(g < 200_000, "second onResult under 200k");
    }

    // ------------------------------------------------------------------ timeout, retry, skip

    function test_Timeout_ThreeDaysIsFailureDatedAtDeadline() public {
        _fill(5, "");
        uint256 ordered = c.orderedAt();
        vm.warp(ordered + 3 days - 1);
        Check.eq(_state(), 1, "still building");
        Check.eq(c.failedAt(), 0, "not failed");
        vm.warp(ordered + 3 days + 500);
        Check.eq(_state(), 2, "failed");
        Check.eq(c.failedAt(), ordered + 3 days, "dated 3 days after the order");
    }

    function test_Timeout_LateResultBeforeRetryCounts() public {
        _fill(5, "");
        vm.warp(block.timestamp + 5 days);
        Check.eq(_state(), 2, "failed");
        Check.isTrue(intake.complete(intake.lastRequestId(), keccak256(PROOF), "late"), "late result counts");
        Check.eq(c.round(), 2, "built");
        Check.eq(c.lastBuiltRound(), 1, "last built");
    }

    function test_Timeout_LateFailureDatedAtDeadline() public {
        _fill(5, "");
        uint256 ordered = c.orderedAt();
        vm.warp(ordered + 4 days);
        Check.isTrue(intake.fail(intake.lastRequestId(), 1, "late"), "late failure counts");
        Check.eq(c.failedAt(), ordered + 3 days, "dated at the deadline");
    }

    function test_Retry_OnlyWhenFailed() public {
        address u = _user();
        vm.prank(u);
        vm.expectRevert(Changeme.NotFailed.selector);
        c.retry("");
        _fill(5, "");
        vm.prank(u);
        vm.expectRevert(Changeme.NotFailed.selector);
        c.retry("");
    }

    function test_Retry_AnyoneWholePriceSameRoundSameKind() public {
        _fill(5, "");
        bytes32 first = intake.lastRequestId();
        intake.fail(first, 1, "x");
        uint256 have = c.collected();
        address u = _user();
        uint256 before = _bal(u);
        vm.prank(u);
        c.retry("");
        Check.eq(before - _bal(u), P_OPEN, "whole price");
        Check.eq(c.collected(), have, "surplus untouched");
        Check.eq(c.round(), 1, "same round");
        Check.eq(_state(), 1, "building");
        MockIntake.Request memory r = intake.lastRequest();
        Check.eq(r.action, OPEN, "same kind");
        Check.eq(r.body, ChangemeBody.open(ChangemeObjective.render(1, _msgs(1))), "same body");
        Check.isTrue(c.requestId() != first, "new id");
        Check.isTrue(!intake.complete(first, keccak256(PROOF), "old"), "old id refused after retry");
    }

    function test_Retry_AfterTimeoutRefusesOldCallback() public {
        _fill(5, "");
        bytes32 first = intake.lastRequestId();
        vm.warp(block.timestamp + 3 days);
        vm.prank(_user());
        c.retry("");
        Check.isTrue(!intake.complete(first, keccak256(PROOF), "late"), "late after retry refused");
        Check.isTrue(intake.complete(intake.lastRequestId(), keccak256(PROOF), "new"), "new id accepted");
    }

    function test_Retry_ContinueKindUsesStoredParent() public {
        _buildRound1();
        _fill(5, PROOF);
        intake.fail(intake.lastRequestId(), 1, "x");
        address u = _user();
        uint256 before = _bal(u);
        bytes memory expected = c.nextBody("");
        vm.prank(u);
        c.retry("");
        Check.eq(before - _bal(u), P_CONT, "whole continue price");
        MockIntake.Request memory r = intake.lastRequest();
        Check.eq(r.action, CONT, "continue");
        Check.eq(r.body, ChangemeBody.next(ID, ChangemeObjective.render(2, _msgs(2))), "stored parent");
        Check.eq(r.body, expected, "nextBody while failed");
    }

    function test_Retry_JobIdOrdersContinueUnstored() public {
        _fill(5, "");
        intake.fail(intake.lastRequestId(), 1, "x");
        address u = _user();
        vm.prank(u);
        c.retry(ID2);
        MockIntake.Request memory r = intake.lastRequest();
        Check.eq(r.action, CONT, "continue");
        Check.eq(r.amount, P_CONT, "continue price");
        Check.eq(r.body, ChangemeBody.next(ID2, ChangemeObjective.render(1, _msgs(1))), "body from given id");
        Check.eq(c.parent(), "", "not stored");
        intake.fail(intake.lastRequestId(), 1, "x");
        vm.prank(u);
        c.retry("");
        Check.eq(intake.lastRequest().action, OPEN, "empty repeats the last regular kind");
    }

    function test_Retry_RejectsBadJobId() public {
        _fill(5, "");
        intake.fail(intake.lastRequestId(), 1, "x");
        address u = _user();
        vm.startPrank(u);
        vm.expectRevert(Changeme.BadParent.selector);
        c.retry("83037B2a-00ec-4f10-9019-d80d9ac76f6d");
        vm.expectRevert(Changeme.BadParent.selector);
        c.retry("83037b2a-00ec-4f10-9019-d80d9ac76f6");
        vm.stopPrank();
    }

    function test_Skip_OneDayAfterFailureNextRound() public {
        _fill(5, "");
        bytes32 id = intake.lastRequestId();
        intake.fail(id, 1, "x");
        uint256 failed = c.failedAt();
        vm.expectRevert(abi.encodeWithSelector(Changeme.TooEarly.selector, failed + 1 days));
        c.skip();
        vm.warp(failed + 1 days);
        vm.expectEmit(address(c));
        emit Changeme.Skipped(1, id);
        c.skip();
        Check.eq(c.round(), 2, "next round");
        Check.eq(_state(), 0, "collecting");
        Check.eq(c.action(), OPEN, "still open: no build succeeded");
        Check.eq(c.lastBuiltRound(), 0, "nothing built");
        Check.isTrue(!intake.complete(id, keccak256(PROOF), "late"), "callback after skip refused");
        _fill(5, "");
        Check.contains(string(intake.lastRequest().body), "cards/2.png", "round 2 body");
    }

    function test_Skip_AfterTimeoutCountsFromDeadline() public {
        _fill(5, "");
        uint256 ordered = c.orderedAt();
        vm.warp(ordered + 4 days - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.TooEarly.selector, ordered + 4 days));
        c.skip();
        vm.warp(ordered + 4 days);
        c.skip();
        Check.eq(c.round(), 2, "next round");
    }

    function test_Skip_OnlyWhenFailed() public {
        vm.expectRevert(Changeme.NotFailed.selector);
        c.skip();
    }

    // ------------------------------------------------------------------ versions and cards

    function test_Version_NodeIsMadeByChat() public pure {
        Check.eq(ChangemeVersion.NODE, EnsNames.namehash("made-by-chat.identitymd.eth"), "namehash");
    }

    function test_Version_SaveStoresForLastBuiltRound() public {
        resolver.setContenthash(ChangemeVersion.NODE, CH_ONE);
        Check.isTrue(!c.save(), "nothing built yet");
        _buildRound1();
        vm.expectEmit(address(c));
        emit Changeme.VersionSaved(1, ONE);
        Check.isTrue(c.save(), "saved");
        Check.eq(c.cidOf(1), ONE, "round 1 CID");
        Check.isTrue(!c.save(), "unchanged");
        Check.eq(c.cidOf(2), "", "round 2 none");
    }

    function test_Version_OrderSavesAndNewestOnly() public {
        _buildRound1();
        resolver.setContenthash(ChangemeVersion.NODE, CH_ONE);
        _fill(5, PROOF); // the order saves round 1's version
        Check.eq(c.cidOf(1), ONE, "saved by order");
        intake.complete(intake.lastRequestId(), keccak256("r2"), "u");
        Check.isTrue(!c.save(), "same CID is not stored for round 2");
        Check.eq(c.cidOf(2), "", "round 2 none yet");
        resolver.setContenthash(ChangemeVersion.NODE, CH_TWO);
        Check.isTrue(c.save(), "new CID");
        Check.eq(c.cidOf(2), TWO, "round 2");
        Check.eq(c.cidOf(1), ONE, "round 1 kept");
    }

    function test_Version_IgnoresInvalidContenthash() public {
        _buildRound1();
        bytes memory swarm = CH_ONE;
        swarm[0] = 0xe4;
        resolver.setContenthash(ChangemeVersion.NODE, swarm);
        Check.isTrue(!c.save(), "swarm");
        resolver.setContenthash(ChangemeVersion.NODE, "");
        Check.isTrue(!c.save(), "empty");
        Check.eq(c.cidOf(1), "", "none");
    }

    function test_Version_BrokenEnsNeverBlocksOrder() public {
        _buildRound1();
        resolver.setMode(MockEnsResolver.Mode.BurnGas);
        _fill(4, "");
        uint256 snap = vm.snapshotState();
        _addAs(_user(), "fifth", false, PROOF);
        Check.eq(_state(), 1, "ordered with a gas-burning resolver");
        vm.revertToState(snap);
        resolver.setMode(MockEnsResolver.Mode.Revert);
        _addAs(_user(), "fifth", false, PROOF);
        Check.eq(_state(), 1, "ordered with a reverting resolver");
        vm.revertToState(snap);
        resolver.setMode(MockEnsResolver.Mode.Garbage);
        _addAs(_user(), "fifth", false, PROOF);
        Check.eq(_state(), 1, "ordered with garbage");
        vm.revertToState(snap);
        resolver.setMode(MockEnsResolver.Mode.Oversized);
        _addAs(_user(), "fifth", false, PROOF);
        Check.eq(_state(), 1, "ordered with an oversized answer");
        vm.revertToState(snap);
        registry.setRevert(true);
        _addAs(_user(), "fifth", false, PROOF);
        Check.eq(_state(), 1, "ordered with a reverting registry");
        Check.eq(c.cidOf(1), "", "nothing stored");
    }

    function test_Card_SvgUntilCidThenIpfs() public {
        _fill(5, "");
        string memory before = _image(1);
        Check.contains(before, '"image":"data:image/svg+xml;base64,', "svg before");
        intake.complete(intake.lastRequestId(), keccak256(PROOF), "u");
        _addAs(_user(), "round two", false, "");
        resolver.setContenthash(ChangemeVersion.NODE, CH_ONE);
        c.save();
        Check.contains(_image(1), string.concat('"image":"ipfs://', ONE, '/cards/1.png"'), "ipfs after");
        Check.contains(_image(6), '"image":"data:image/svg+xml;base64,', "round 2 still svg");
    }
}
