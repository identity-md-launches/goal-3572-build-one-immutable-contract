// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm, WithVm} from "../utils/Vm.sol";
import {Check} from "../utils/Check.sol";
import {MockIMD} from "./MockIMD.sol";
import {MockIntake} from "./MockIntake.sol";
import {MockEnsRegistry, MockEnsResolver, EnsNames} from "./MockEns.sol";
import {CardAccepter, CardRefuser, CardReentrant} from "./Receivers.sol";

/// @dev Callback sink used to observe what MockIntake delivers.
contract CallbackSink {
    bytes32 public id;
    bytes32 public resultHash;
    string public uri;
    uint8 public status;
    bytes32 public reason;
    uint16 public a;
    uint16 public b;
    bytes public extra;
    uint256 public gasAtEntry;
    uint256 public results;
    uint256 public failures;
    bool public burn;
    bool public refuse;

    error Refused();

    function setBurn(bool on) external {
        burn = on;
    }

    function setRefuse(bool on) external {
        refuse = on;
    }

    function onResult(bytes32 id_, bytes32 hash_, string calldata uri_) external {
        uint256 g = gasleft();
        if (refuse) revert Refused();
        if (burn) {
            while (true) {}
        }
        gasAtEntry = g;
        id = id_;
        resultHash = hash_;
        uri = uri_;
        ++results;
    }

    function onFailure(bytes32 id_, uint8 status_, bytes32 reason_, uint16 a_, uint16 b_, bytes calldata extra_)
        external
    {
        gasAtEntry = gasleft();
        id = id_;
        status = status_;
        reason = reason_;
        a = a_;
        b = b_;
        extra = extra_;
        ++failures;
    }

    /// @dev Cheapest possible callback, for the overhead figure.
    function noop(bytes32, bytes32, string calldata) external {}
}

/// @dev A payer contract that orders through MockIntake and can be re-entered.
contract Payer {
    MockIntake public intake;
    MockIMD public imd;
    uint256 public pokes;
    bool public locked;

    error Locked();

    constructor(MockIntake intake_, MockIMD imd_) {
        intake = intake_;
        imd = imd_;
    }

    function order(bytes32 action, bytes calldata body, address target, uint256 amount) external returns (bytes32) {
        if (locked) revert Locked();
        locked = true;
        imd.approve(address(intake), amount);
        bytes32 id = intake.requestWithFailure(
            action,
            body,
            MockIntake.Callback(target, CallbackSink.onResult.selector),
            CallbackSink.onFailure.selector,
            address(imd),
            amount
        );
        locked = false;
        return id;
    }

    function poke() external {
        if (locked) revert Locked();
        ++pokes;
    }

    function pokeWhileOpen() external {
        ++pokes;
    }
}

contract MocksTest is WithVm {
    using Check for uint256;
    using Check for address;
    using Check for bytes32;
    using Check for bool;
    using Check for bytes;

    MockIMD imd;
    MockIntake intake;
    CallbackSink sink;
    Payer payer;
    bytes32 constant ACTION = keccak256("job.open");
    uint256 constant PRICE = 1e17;

    function setUp() public {
        imd = new MockIMD();
        intake = new MockIntake();
        sink = new CallbackSink();
        payer = new Payer(intake, imd);
        intake.setPrice(ACTION, address(imd), PRICE);
        imd.mint(address(payer), 10 ether);
    }

    // ------------------------------------------------------------ MockIMD

    function testImdMetadataAndMint() public {
        uint256(imd.decimals()).eq(18, "decimals");
        imd.mint(address(1), 5);
        imd.balanceOf(address(1)).eq(5, "balance");
        imd.totalSupply().eq(10 ether + 5, "supply");
    }

    function testImdTransferFromSpendsAllowance() public {
        imd.mint(address(this), 100);
        imd.approve(address(2), 60);
        vm.prank(address(2));
        imd.transferFrom(address(this), address(3), 40).eq(true, "ret");
        imd.allowance(address(this), address(2)).eq(20, "allowance");
        imd.balanceOf(address(3)).eq(40, "to");
        vm.prank(address(2));
        vm.expectRevert(abi.encodeWithSelector(MockIMD.InsufficientAllowance.selector, address(2), 20, 21));
        imd.transferFrom(address(this), address(3), 21);
    }

    function testImdInfiniteAllowanceNotSpent() public {
        imd.mint(address(this), 100);
        imd.approve(address(2), type(uint256).max);
        vm.prank(address(2));
        imd.transferFrom(address(this), address(3), 100);
        imd.allowance(address(this), address(2)).eq(type(uint256).max, "allowance");
    }

    function testImdInsufficientBalance() public {
        vm.expectRevert(abi.encodeWithSelector(MockIMD.InsufficientBalance.selector, address(this), 0, 1));
        imd.transfer(address(1), 1);
    }

    function testImdReturnFalseMovesNothing() public {
        imd.mint(address(this), 100);
        imd.approve(address(2), 100);
        imd.setTransferFromMode(MockIMD.TransferFromMode.ReturnFalse, 0);
        vm.prank(address(2));
        imd.transferFrom(address(this), address(3), 50).eq(false, "ret");
        imd.balanceOf(address(this)).eq(100, "unchanged");
        imd.allowance(address(this), address(2)).eq(100, "allowance");
    }

    function testImdRevertMode() public {
        imd.setTransferFromMode(MockIMD.TransferFromMode.Revert, 0);
        vm.expectRevert(MockIMD.TransferFromBlocked.selector);
        imd.transferFrom(address(this), address(3), 0);
    }

    function testImdFeeMode() public {
        imd.mint(address(this), 1000);
        imd.approve(address(2), 1000);
        imd.setTransferFromMode(MockIMD.TransferFromMode.Fee, 250); // 2.5%
        vm.prank(address(2));
        imd.transferFrom(address(this), address(3), 1000);
        imd.balanceOf(address(3)).eq(975, "net");
        imd.balanceOf(address(imd)).eq(25, "fee kept");
        imd.balanceOf(address(this)).eq(0, "from");
        imd.totalSupply().eq(10 ether + 1000, "supply");
        vm.expectRevert(abi.encodeWithSelector(MockIMD.FeeTooHigh.selector, uint16(10_001)));
        imd.setTransferFromMode(MockIMD.TransferFromMode.Fee, 10_001);
    }

    // ------------------------------------------------------------ MockIntake

    function testPriceOf() public {
        intake.priceOf(ACTION, address(imd)).eq(PRICE, "set");
        intake.priceOf(ACTION, address(1)).eq(0, "other asset");
        intake.priceOf(bytes32(0), address(imd)).eq(0, "other action");
    }

    function testRequestRecordsEverythingAndPulls() public {
        bytes memory body = bytes('{"objective":"x"}');
        bytes32 id = payer.order(ACTION, body, address(sink), PRICE + 1);
        MockIntake.Request memory r = intake.request(id);
        r.exists.eq(true, "exists");
        r.caller.eq(address(payer), "caller");
        r.action.eq(ACTION, "action");
        r.body.eq(body, "body");
        r.target.eq(address(sink), "target");
        Check.eq4(r.selector, CallbackSink.onResult.selector, "selector");
        Check.eq4(r.onFailure, CallbackSink.onFailure.selector, "onFailure");
        r.asset.eq(address(imd), "asset");
        r.amount.eq(PRICE + 1, "amount");
        r.received.eq(PRICE + 1, "received");
        r.price.eq(PRICE, "price");
        imd.balanceOf(address(intake)).eq(PRICE + 1, "pulled");
        intake.requestCount().eq(1, "count");
        intake.lastRequestId().eq(id, "last");
    }

    function testRequestIdsAreFreshAndSaltDependent() public {
        bytes32 a = payer.order(ACTION, "", address(sink), PRICE);
        bytes32 b = payer.order(ACTION, "", address(sink), PRICE);
        Check.isTrue(a != b, "same block differs");
        Check.isTrue(a != bytes32(uint256(1)) && b != bytes32(uint256(2)), "not a bare counter");
        uint256 snap = vm.snapshotState();
        bytes32 c = payer.order(ACTION, "", address(sink), PRICE);
        vm.revertToState(snap);
        intake.setSalt(keccak256("other"));
        bytes32 d = payer.order(ACTION, "", address(sink), PRICE);
        Check.isTrue(c != d, "salt changes id at same nonce");
    }

    function testRequestRevertsActionNotSold() public {
        bytes32 other = keccak256("job.continue");
        vm.expectRevert(abi.encodeWithSelector(MockIntake.ActionNotSold.selector, other, address(imd)));
        payer.order(other, "", address(sink), PRICE);
    }

    function testRequestRevertsPriceNotMet() public {
        vm.expectRevert(abi.encodeWithSelector(MockIntake.PriceNotMet.selector, PRICE, PRICE - 1));
        payer.order(ACTION, "", address(sink), PRICE - 1);
    }

    function testRequestRevertsOnFalseTransfer() public {
        imd.setTransferFromMode(MockIMD.TransferFromMode.ReturnFalse, 0);
        vm.expectRevert(MockIntake.TransferFailed.selector);
        payer.order(ACTION, "", address(sink), PRICE);
    }

    function testRequestBubblesRevertingTransfer() public {
        imd.setTransferFromMode(MockIMD.TransferFromMode.Revert, 0);
        vm.expectRevert(MockIMD.TransferFromBlocked.selector);
        payer.order(ACTION, "", address(sink), PRICE);
    }

    function testRequestWithFeeTokenRecordsReceived() public {
        imd.setTransferFromMode(MockIMD.TransferFromMode.Fee, 1000);
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        intake.request(id).received.eq(PRICE * 9 / 10, "received");
        intake.request(id).amount.eq(PRICE, "amount");
    }

    function testRequestEmits() public {
        vm.recordLogs();
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(intake) && logs[i].topics[0] == MockIntake.Requested.selector) {
                logs[i].topics[1].eq(id, "id topic");
                found = true;
            }
        }
        found.eq(true, "Requested emitted");
    }

    function testCompleteDeliversWithExactGas() public {
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        bytes32 h = keccak256("result.json");
        intake.complete(id, h, "ipfs://cid").eq(true, "delivered");
        sink.id().eq(id, "id");
        sink.resultHash().eq(h, "hash");
        Check.eq(sink.uri(), "ipfs://cid", "uri");
        MockIntake.Delivery memory d = intake.delivery(id);
        d.count.eq(1, "count");
        d.delivered.eq(true, "delivered");
        // the callee starts with 200,000 gas minus the calldata decoding it did before gasleft()
        emit GasFigure("onResult gasleft at entry", sink.gasAtEntry());
        Check.isTrue(sink.gasAtEntry() <= 200_000 && sink.gasAtEntry() > 195_000, "gas at entry");
        Check.isTrue(d.gasUsed > 0 && d.gasUsed < 200_000, "gasUsed");
        // repeat is allowed
        intake.complete(id, h, "ipfs://cid").eq(true, "again");
        intake.delivery(id).count.eq(2, "count 2");
        sink.results().eq(2, "results 2");
    }

    function testCompleteReportsRevertWithoutReverting() public {
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        sink.setRefuse(true);
        intake.complete(id, bytes32(0), "").eq(false, "not delivered");
        MockIntake.Delivery memory d = intake.delivery(id);
        d.delivered.eq(false, "flag");
        d.returnData.eq(abi.encodeWithSelector(CallbackSink.Refused.selector), "revert data");
    }

    function testCompleteOutOfGasTargetUsesAll200k() public {
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        sink.setBurn(true);
        intake.complete(id, bytes32(0), "").eq(false, "oog");
        Check.isTrue(intake.delivery(id).gasUsed >= 200_000, "all gas used");
    }

    function testCompleteUnknownIdReverts() public {
        vm.expectRevert(abi.encodeWithSelector(MockIntake.UnknownRequest.selector, bytes32(uint256(7))));
        intake.complete(bytes32(uint256(7)), bytes32(0), "");
    }

    function testCompleteToCodelessTargetIsNotDelivered() public {
        bytes32 id = payer.order(ACTION, "", address(0xBEEF), PRICE);
        intake.complete(id, bytes32(0), "").eq(false, "no code");
    }

    function testCompleteNeedsEnoughGas() public {
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        (bool ok, bytes memory ret) =
            address(intake).call{gas: 150_000}(abi.encodeCall(MockIntake.complete, (id, bytes32(0), "")));
        ok.eq(false, "reverted");
        Check.eq4(bytes4(ret), MockIntake.NotEnoughGasForCallback.selector, "error");
    }

    function testOnFailureCallbackDeliversArgs() public {
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        intake.fail(id, 3, keccak256("timeout")).eq(true, "delivered");
        sink.id().eq(id, "id");
        uint256(sink.status()).eq(3, "status");
        sink.reason().eq(keccak256("timeout"), "reason");
        uint256(sink.a()).eq(0, "a");
        uint256(sink.b()).eq(0, "b");
        sink.extra().eq("", "extra");
        emit GasFigure("onFailure gasleft at entry", sink.gasAtEntry());
        Check.isTrue(sink.gasAtEntry() <= 200_000 && sink.gasAtEntry() > 195_000, "gas at entry");
        intake.fail(id, 4, bytes32(0)).eq(true, "repeat");
        sink.failures().eq(2, "failures");
        intake.delivery(id).count.eq(2, "count");
    }

    function testDeliverRawForgedId() public {
        bytes32 forged = keccak256("forged");
        bytes memory data = abi.encodeCall(CallbackSink.onResult, (forged, bytes32(0), "x"));
        intake.deliverRaw(forged, address(sink), data).eq(true, "delivered");
        sink.id().eq(forged, "id");
        intake.delivery(forged).count.eq(1, "count");
    }

    function testReenterRecorded() public {
        intake.setReenter(true, abi.encodeCall(Payer.poke, ()), false);
        payer.order(ACTION, "", address(sink), PRICE);
        intake.lastReenterOk().eq(false, "guard hit");
        Check.eq4(bytes4(intake.lastReenterReturn()), Payer.Locked.selector, "Locked");
        payer.pokes().eq(0, "no poke");
    }

    function testReenterBubbles() public {
        intake.setReenter(true, abi.encodeCall(Payer.poke, ()), true);
        vm.expectRevert(Payer.Locked.selector);
        payer.order(ACTION, "", address(sink), PRICE);
    }

    function testReenterSucceeds() public {
        intake.setReenter(true, abi.encodeCall(Payer.pokeWhileOpen, ()), true);
        payer.order(ACTION, "", address(sink), PRICE);
        intake.lastReenterOk().eq(true, "ok");
        payer.pokes().eq(1, "poked");
    }

    // ------------------------------------------------------------ MockEns

    function testNamehash() public pure {
        EnsNames.namehash("").eq(bytes32(0), "root");
        EnsNames.namehash("eth").eq(0x93cdeb708b7545dc668eb9280176169d1c33cfd8ed6f04690a0bcc88a93fc4ae, "eth");
        EnsNames.namehash("made-by-chat.identitymd.eth").eq(
            0xc6b13660620ed6a877c2494c7be2cdfdd507666f344d3c004656e51cb7fe5fc8, "made-by-chat"
        );
        EnsNames.ipfsContenthash(hex"0170").eq(hex"e3010170", "contenthash");
    }

    function testEnsNormal() public {
        MockEnsRegistry reg = new MockEnsRegistry();
        MockEnsResolver res = new MockEnsResolver();
        bytes32 node = EnsNames.namehash("made-by-chat.identitymd.eth");
        reg.resolver(node).eq(address(0), "unset");
        reg.setResolver(node, address(res));
        reg.resolver(node).eq(address(res), "set");
        res.contenthash(node).eq("", "empty");
        res.setContenthash(node, hex"e30101701220aa");
        res.contenthash(node).eq(hex"e30101701220aa", "hash");
        reg.setRevert(true);
        vm.expectRevert(MockEnsRegistry.RegistryDown.selector);
        reg.resolver(node);
    }

    function testEnsResolverRevert() public {
        MockEnsResolver res = new MockEnsResolver();
        res.setMode(MockEnsResolver.Mode.Revert);
        vm.expectRevert(MockEnsResolver.ResolverDown.selector);
        res.contenthash(bytes32(0));
    }

    function testEnsResolverBurnsAllGas() public {
        MockEnsResolver res = new MockEnsResolver();
        res.setMode(MockEnsResolver.Mode.BurnGas);
        uint256 g0 = gasleft();
        (bool ok,) = address(res).call{gas: 50_000}(abi.encodeCall(MockEnsResolver.contenthash, (bytes32(0))));
        uint256 used = g0 - gasleft();
        ok.eq(false, "failed");
        Check.isTrue(used >= 50_000, "all gas burnt");
    }

    function testEnsResolverOversized() public {
        MockEnsResolver res = new MockEnsResolver();
        res.setMode(MockEnsResolver.Mode.Oversized);
        res.setOversizeLength(5000);
        bytes memory h = res.contenthash(bytes32(0));
        h.length.eq(5000, "length");
        Check.isTrue(h[4999] == bytes1(0xff), "filled");
    }

    function testEnsResolverGarbage() public {
        MockEnsResolver res = new MockEnsResolver();
        res.setMode(MockEnsResolver.Mode.Garbage);
        (bool ok, bytes memory ret) = address(res).staticcall(abi.encodeCall(MockEnsResolver.contenthash, (bytes32(0))));
        ok.eq(true, "returns");
        ret.eq(hex"abcdef", "raw");
        // a typed call fails to decode this in the caller's frame (not catchable by try/catch)
    }

    // ------------------------------------------------------------ Receivers

    function testAccepter() public {
        CardAccepter acc = new CardAccepter();
        vm.prank(address(0xC0));
        Check.eq4(acc.onERC721Received(address(1), address(2), 3, hex"04"), bytes4(0x150b7a02), "selector");
        acc.received().eq(1, "count");
        acc.lastToken().eq(address(0xC0), "token");
        acc.lastOperator().eq(address(1), "op");
        acc.lastFrom().eq(address(2), "from");
        acc.lastTokenId().eq(3, "id");
        acc.lastData().eq(hex"04", "data");
    }

    function testRefuser() public {
        CardRefuser ref = new CardRefuser();
        vm.expectRevert(CardRefuser.CardsRefused.selector);
        ref.onERC721Received(address(1), address(2), 3, "");
        ref.setAnswerWrongSelector(true);
        Check.eq4(ref.onERC721Received(address(1), address(2), 3, ""), bytes4(0xdeadbeef), "wrong");
    }

    function testReentrantReceiver() public {
        CardReentrant r = new CardReentrant();
        Check.eq4(r.onERC721Received(address(0), address(0), 0, ""), bytes4(0x150b7a02), "unarmed");
        r.calls().eq(0, "no call");
        r.arm(address(payer), abi.encodeCall(Payer.pokeWhileOpen, ()), true);
        r.onERC721Received(address(0), address(0), 0, "");
        payer.pokes().eq(1, "poked");
        r.lastOk().eq(true, "ok");
        // failing call recorded or bubbled
        r.arm(address(imd), abi.encodeCall(MockIMD.transfer, (address(1), 1)), false);
        r.onERC721Received(address(0), address(0), 0, "");
        r.lastOk().eq(false, "recorded");
        r.arm(address(imd), abi.encodeCall(MockIMD.transfer, (address(1), 1)), true);
        vm.expectRevert(abi.encodeWithSelector(MockIMD.InsufficientBalance.selector, address(r), 0, 1));
        r.onERC721Received(address(0), address(0), 0, "");
    }

    function testReentrantExec() public {
        CardReentrant r = new CardReentrant();
        imd.mint(address(r), 10);
        r.exec(address(imd), abi.encodeCall(MockIMD.transfer, (address(5), 4)));
        imd.balanceOf(address(5)).eq(4, "moved");
        vm.expectRevert(abi.encodeWithSelector(MockIMD.InsufficientBalance.selector, address(r), 6, 7));
        r.exec(address(imd), abi.encodeCall(MockIMD.transfer, (address(5), 7)));
    }

    // ------------------------------------------------------------ gas figures (logged via events in -vvvv)

    event GasFigure(string what, uint256 gas);

    function testGasFigures() public {
        bytes32 id = payer.order(ACTION, "", address(sink), PRICE);
        intake.complete(id, keccak256("r"), "ipfs://x");
        uint256 cold = intake.delivery(id).gasUsed;
        emit GasFigure("onResult sink storing 4 slots + string", cold);
        bytes memory data = abi.encodeCall(CallbackSink.noop, (id, bytes32(0), ""));
        intake.deliverRaw(id, address(sink), data);
        uint256 noop = intake.delivery(id).gasUsed;
        emit GasFigure("noop callback (call overhead)", noop);
        Check.isTrue(noop < 5_000, "overhead small");
        intake.fail(id, 1, bytes32(0));
        emit GasFigure("onFailure sink", intake.delivery(id).gasUsed);
    }
}
