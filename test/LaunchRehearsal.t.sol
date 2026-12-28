// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH04} from "../src/TimeLockMerkleDropH04.sol";
import {Deploy} from "../script/Deploy.s.sol";

/// @notice Deploys from creation code the way a factory would. Reads no environment variable.
contract Create2Factory {
    function deploy(bytes memory code, bytes32 salt) external returns (address created) {
        assembly ("memory-safe") {
            created := create2(0, add(code, 32), mload(code), salt)
        }
        require(created != address(0) && created.code.length > 0, "constructor failed");
    }
}

/// @notice Local rehearsal of what a contracts-only launch requires of the built bytecode.
contract LaunchRehearsalTest is Test {
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    Create2Factory internal factory;

    function setUp() public {
        factory = new Create2Factory();
    }

    function _launch(bytes32 salt) internal returns (TimeLockMerkleDropH04) {
        // No constructor arguments: the init code is the creation code and nothing else.
        return TimeLockMerkleDropH04(payable(factory.deploy(type(TimeLockMerkleDropH04).creationCode, salt)));
    }

    function test_launch_deploysThroughAFactoryWithNoArgumentsAndNoValue() public {
        vm.chainId(11_155_111);
        TimeLockMerkleDropH04 drop = _launch(bytes32(uint256(1)));
        assertEq(drop.symbol(), "TLMD04");
        assertEq(drop.totalSupply(), 0);
        assertEq(address(drop).balance, 0);
    }

    function test_launch_ownerIsNeitherFactoryNorOriginNorDeployer() public {
        vm.prank(makeAddr("launchWallet"), makeAddr("launchWallet"));
        TimeLockMerkleDropH04 drop = _launch(bytes32(uint256(2)));
        assertEq(drop.owner(), LAUNCH_OWNER);
        assertTrue(drop.owner() != address(factory), "factory must not own");
        assertTrue(drop.owner() != makeAddr("launchWallet"), "launch wallet must not own");
        assertTrue(drop.owner() != address(this), "test contract must not own");
    }

    function test_launch_constructorNeedsNoOtherContractAndNoParticularTime() public {
        // An empty chain at genesis time: nothing to call, timestamp far before the window.
        vm.warp(0);
        vm.roll(0);
        _launch(bytes32(uint256(3)));
        vm.warp(1_798_750_800 + 1);
        _launch(bytes32(uint256(4)));
    }

    function test_launch_contractNameFitsTheManifest() public pure {
        assertLe(bytes("TimeLockMerkleDropH04").length, 32);
    }

    /// @dev Same walk as the launch floor: only reachable bytes count as instructions.
    function test_launch_runtimeIsBoundedAndHasNoEscapeOpcodes() public {
        bytes memory code = address(_launch(bytes32(uint256(5)))).code;
        assertGt(code.length, 0, "missing runtime");
        assertLe(code.length, 24_576, "runtime exceeds EIP-170");
        assertLe(type(TimeLockMerkleDropH04).creationCode.length, 49_152, "init code too large");
        bool reachable = true;
        for (uint256 j; j < code.length; ++j) {
            uint8 op = uint8(code[j]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                j += op - 0x5f;
                continue;
            }
            if (reachable) assertTrue(op != 0xf4 && op != 0xf2 && op != 0xff, "forbidden opcode");
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) reachable = false;
        }
    }

    function test_launch_bytecodeIsFullyLinked() public pure {
        // An unlinked library leaves a "__$" placeholder; the creation code must be deployable as built.
        bytes memory code = type(TimeLockMerkleDropH04).creationCode;
        for (uint256 i; i + 2 < code.length; ++i) {
            assertFalse(code[i] == "_" && code[i + 1] == "_" && code[i + 2] == "$", "unlinked library");
        }
    }

    function test_deployScript_deployFunctionBuildsTheSameContract() public {
        Deploy script = new Deploy();
        TimeLockMerkleDropH04 drop = script.deploy();
        assertEq(drop.owner(), LAUNCH_OWNER, "owner does not depend on who runs the script");
        assertTrue(drop.owner() != address(script));
        assertEq(address(drop).code, address(_launch(bytes32(uint256(6)))).code, "same runtime either way");
    }

    function test_deployScript_runRefusesAnyChainButSepolia() public {
        Deploy script = new Deploy();
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, 11_155_111, 1));
        script.run();
    }
}
