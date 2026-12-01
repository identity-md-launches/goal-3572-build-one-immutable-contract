// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ChangemeVersion} from "../../src/versions/ChangemeVersion.sol";

interface Vm {
    function expectRevert(bytes calldata) external;
}

contract VersionRegistryDouble {
    address public resolverAddress;
    bool public shouldRevert;
    function set(address value, bool revertIt) external { resolverAddress = value; shouldRevert = revertIt; }
    function resolver(bytes32) external view returns (address) {
        require(!shouldRevert, "registry revert");
        return resolverAddress;
    }
}

contract GoodResolverDouble {
    bytes public answer;
    function set(bytes calldata value) external { answer = value; }
    function contenthash(bytes32) external view returns (bytes memory) { return answer; }
}

contract RevertingResolverDouble {
    function contenthash(bytes32) external pure returns (bytes memory) { revert("resolver revert"); }
}

contract TextHarness {
    function render(bytes calldata value) external pure returns (string memory) { return ChangemeVersion.text(value); }
}

contract MalformedResolverDouble {
    uint8 public mode;
    function set(uint8 value) external { mode = value; }
    fallback() external {
        if (mode == 1) assembly { mstore(0, 32) return(0, 32) }
        if (mode == 2) assembly { mstore(0, 32) mstore(32, 65) return(0, 64) }
        if (mode == 3) assembly { mstore(0, 64) mstore(32, 0) return(0, 96) }
        if (mode == 4) assembly { mstore(0, 32) mstore(32, 64) mstore(64, 0) mstore(96, 0) return(0, 161) }
    }
}

contract ChangemeVersionTest {
    bytes32 private constant NODE = 0xc6b13660620ed6a877c2494c7be2cdfdd507666f344d3c004656e51cb7fe5fc8;
    string private constant ONE = "bafybeibj6lixxzqtsb45ysdjnupvqkufgdvzqbnvmhw2kf7cfkesy7r7d4";
    string private constant TWO = "bafybeicghdxs4vl2svotil3kponb6g74f6fjn4ptfmgeqssbo6ayfp44lq";

    function testCidVectors() public pure {
        (bool ok, bytes memory first) = ChangemeVersion.cid(hex"e3010170122029f2d17be6139079dc48696d1f582a8530eb9805b561eda517e22a892c7e3f1f");
        require(ok && keccak256(bytes(ChangemeVersion.text(first))) == keccak256(bytes(ONE)), "first vector");
        (ok, first) = ChangemeVersion.cid(hex"e301017012204638ef2e557a955d342f6a7b9a1f1bfc2f8a96f1f32b0c484a41778182bf9c5c");
        require(ok && keccak256(bytes(ChangemeVersion.text(first))) == keccak256(bytes(TWO)), "second vector");
    }

    function testCidRejectsEveryWrongPrefixAndLength() public pure {
        bytes memory valid = hex"e3010170122029f2d17be6139079dc48696d1f582a8530eb9805b561eda517e22a892c7e3f1f";
        (bool ok,) = ChangemeVersion.cid(new bytes(0)); require(!ok, "empty");
        valid[0] = 0xe4; (ok,) = ChangemeVersion.cid(valid); require(!ok, "swarm");
        valid[0] = 0xe5; (ok,) = ChangemeVersion.cid(valid); require(!ok, "ipns");
        valid[0] = 0xe3; valid[3] = 0x71; (ok,) = ChangemeVersion.cid(valid); require(!ok, "codec");
        valid[3] = 0x70; valid[5] = 0x21; (ok,) = ChangemeVersion.cid(valid); require(!ok, "hash");
        (ok,) = ChangemeVersion.cid(bytes.concat(valid, hex"00")); require(!ok, "length");
    }

    function testTextRejectsWrongLength() public {
        TextHarness harness = new TextHarness();
        Vm(address(uint160(uint256(keccak256("hevm cheat code"))))).expectRevert(bytes("ChangemeVersion: CID length"));
        harness.render(new bytes(35));
    }

    function testLookupGoodAndEmpty() public {
        VersionRegistryDouble registry = new VersionRegistryDouble();
        GoodResolverDouble resolver = new GoodResolverDouble();
        resolver.set(hex"e3010170122029f2d17be6139079dc48696d1f582a8530eb9805b561eda517e22a892c7e3f1f");
        registry.set(address(resolver), false);
        (bool ok, bytes memory value) = ChangemeVersion.lookup(address(registry), NODE, 100000);
        require(ok && keccak256(value) == keccak256(resolver.answer()), "lookup");
        resolver.set("");
        (ok, value) = ChangemeVersion.lookup(address(registry), NODE, 100000);
        require(ok && value.length == 0, "empty contenthash");
    }

    function testLookupRejectsMissingRevertingAndMalformed() public {
        VersionRegistryDouble registry = new VersionRegistryDouble();
        (bool ok,) = ChangemeVersion.lookup(address(registry), NODE, 30000); require(!ok, "missing");
        registry.set(address(0x1234), false); (ok,) = ChangemeVersion.lookup(address(registry), NODE, 30000); require(!ok, "no code");
        RevertingResolverDouble reverting = new RevertingResolverDouble(); registry.set(address(reverting), false);
        (ok,) = ChangemeVersion.lookup(address(registry), NODE, 30000); require(!ok, "reverting");
        MalformedResolverDouble malformed = new MalformedResolverDouble(); registry.set(address(malformed), false);
        for (uint8 mode = 1; mode < 5; ++mode) {
            malformed.set(mode); (ok,) = ChangemeVersion.lookup(address(registry), NODE, 30000); require(!ok, "malformed");
        }
    }

    function testLookupCapsOversizedReturn() public {
        VersionRegistryDouble registry = new VersionRegistryDouble();
        MalformedResolverDouble oversized = new MalformedResolverDouble();
        oversized.set(4); registry.set(address(oversized), false);
        (bool ok,) = ChangemeVersion.lookup(address(registry), NODE, 30000); require(!ok, "oversized");
    }

    // Gas-report entry points: `forge test --gas-report` reports each hostile case.
    function testGasLookupMissing() public { ChangemeVersion.lookup(address(new VersionRegistryDouble()), NODE, 30000); }
    function testGasLookupReverting() public { VersionRegistryDouble r = new VersionRegistryDouble(); r.set(address(new RevertingResolverDouble()), false); ChangemeVersion.lookup(address(r), NODE, 30000); }
    function testGasLookupMalformed() public { VersionRegistryDouble r = new VersionRegistryDouble(); MalformedResolverDouble m = new MalformedResolverDouble(); m.set(2); r.set(address(m), false); ChangemeVersion.lookup(address(r), NODE, 30000); }
}
