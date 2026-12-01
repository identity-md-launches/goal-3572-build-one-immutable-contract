// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm, WithVm, VM_ADDRESS} from "./Vm.sol";
import {Check} from "./Check.sol";

contract CheckHarness {
    function u(uint256 a, uint256 b) external pure {
        Check.eq(a, b, "u");
    }

    function i(int256 a, int256 b) external pure {
        Check.eq(a, b, "i");
    }

    function ad(address a, address b) external pure {
        Check.eq(a, b, "a");
    }

    function b32(bytes32 a, bytes32 b) external pure {
        Check.eq(a, b, "b32");
    }

    function b4(bytes4 a, bytes4 b) external pure {
        Check.eq4(a, b, "b4");
    }

    function bo(bool a, bool b) external pure {
        Check.eq(a, b, "bo");
    }

    function s(string calldata a, string calldata b) external pure {
        Check.eq(a, b, "s");
    }

    function by(bytes calldata a, bytes calldata b) external pure {
        Check.eq(a, b, "by");
    }

    function t(bool c) external pure {
        Check.isTrue(c, "t");
    }

    function c(string calldata a, string calldata b) external pure {
        Check.contains(a, b, "c");
    }
}

contract Emitter {
    event Ping(uint256 indexed n, string note);

    function ping(uint256 n) external {
        emit Ping(n, "hi");
    }

    function who() external view returns (address sender, address origin) {
        return (msg.sender, tx.origin);
    }

    error Bad();

    function bad() external pure {
        revert Bad();
    }

    function boom() external pure {
        revert("boom");
    }
}

contract UtilsTest is WithVm {
    CheckHarness h;
    Emitter e;
    uint256 stored;

    function setUp() public {
        h = new CheckHarness();
        e = new Emitter();
    }

    function testVmAddress() public pure {
        Check.eq(VM_ADDRESS, address(uint160(uint256(keccak256("hevm cheat code")))), "vm");
    }

    function testCheckPassesOnEqual() public view {
        h.u(1, 1);
        h.i(-1, -1);
        h.ad(address(1), address(1));
        h.b32(bytes32(uint256(2)), bytes32(uint256(2)));
        h.b4(0x12345678, 0x12345678);
        h.bo(true, true);
        h.s("a", "a");
        h.by(hex"01", hex"01");
        h.t(true);
        h.c("hello world", "o w");
        h.c("x", "");
    }

    function testCheckRevertsWithBothValues() public {
        vm.expectRevert(abi.encodeWithSelector(Check.UintMismatch.selector, "u", 1, 2));
        h.u(1, 2);
        vm.expectRevert(abi.encodeWithSelector(Check.IntMismatch.selector, "i", -1, 2));
        h.i(-1, 2);
        vm.expectRevert(abi.encodeWithSelector(Check.AddressMismatch.selector, "a", address(1), address(2)));
        h.ad(address(1), address(2));
        vm.expectRevert(abi.encodeWithSelector(Check.Bytes32Mismatch.selector, "b32", bytes32(0), bytes32(uint256(1))));
        h.b32(bytes32(0), bytes32(uint256(1)));
        vm.expectRevert(abi.encodeWithSelector(Check.Bytes4Mismatch.selector, "b4", bytes4(0x01020304), bytes4(0)));
        h.b4(0x01020304, 0);
        vm.expectRevert(abi.encodeWithSelector(Check.BoolMismatch.selector, "bo", true, false));
        h.bo(true, false);
        vm.expectRevert(abi.encodeWithSelector(Check.StringMismatch.selector, "s", "a", "b"));
        h.s("a", "b");
        vm.expectRevert(abi.encodeWithSelector(Check.BytesMismatch.selector, "by", hex"01", hex"0102"));
        h.by(hex"01", hex"0102");
        vm.expectRevert(abi.encodeWithSelector(Check.NotTrue.selector, "t"));
        h.t(false);
        vm.expectRevert(abi.encodeWithSelector(Check.NotContains.selector, "c", "abc", "abd"));
        h.c("abc", "abd");
        vm.expectRevert(abi.encodeWithSelector(Check.NotContains.selector, "c", "a", "ab"));
        h.c("a", "ab");
    }

    function testPranks() public {
        vm.prank(address(7));
        (address s,) = e.who();
        Check.eq(s, address(7), "prank");
        (s,) = e.who();
        Check.eq(s, address(this), "prank once");
        vm.prank(address(7), address(8));
        (address s2, address o2) = e.who();
        Check.eq(s2, address(7));
        Check.eq(o2, address(8));
        vm.startPrank(address(9));
        (s,) = e.who();
        Check.eq(s, address(9));
        (s,) = e.who();
        Check.eq(s, address(9), "sticky");
        vm.stopPrank();
        (s,) = e.who();
        Check.eq(s, address(this), "stopped");
    }

    function testWarpRoll() public {
        vm.warp(1_000_000);
        Check.eq(block.timestamp, 1_000_000, "warp");
        vm.roll(42);
        Check.eq(block.number, 42, "roll");
    }

    function testExpectRevertForms() public {
        vm.expectRevert();
        e.boom();
        vm.expectRevert(bytes("boom"));
        e.boom();
        vm.expectRevert(abi.encodeWithSignature("Error(string)", "boom"));
        e.boom();
        vm.expectRevert(abi.encodeWithSelector(Check.UintMismatch.selector, "u", 1, 2), address(h));
        h.u(1, 2);
        vm.expectRevert(Emitter.Bad.selector);
        e.bad();
        vm.expectRevert(Emitter.Bad.selector, address(e));
        e.bad();
        vm.expectRevert(address(e));
        e.bad();
    }

    event Ping(uint256 indexed n, string note);

    function testExpectEmitAndLogs() public {
        vm.expectEmit(true, false, false, true, address(e));
        emit Ping(3, "hi");
        e.ping(3);
        vm.expectEmit(address(e));
        emit Ping(4, "hi");
        e.ping(4);
        vm.recordLogs();
        e.ping(5);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        Check.eq(logs.length, 1, "logs");
        Check.eq(logs[0].emitter, address(e));
        Check.eq(logs[0].topics[0], Ping.selector);
        Check.eq(uint256(logs[0].topics[1]), 5);
        Check.eq(abi.decode(logs[0].data, (string)), "hi");
    }

    function testEtch() public {
        address a = address(0xE7C4);
        vm.etch(a, address(e).code);
        (address s,) = Emitter(a).who();
        Check.eq(s, address(this));
    }

    function testSnapshots() public {
        stored = 1;
        uint256 id = vm.snapshotState();
        stored = 2;
        Check.eq(vm.revertToState(id), true, "reverted");
        Check.eq(stored, 1, "restored");
    }
}
