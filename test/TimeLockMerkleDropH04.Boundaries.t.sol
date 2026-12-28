// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH04 as Drop} from "../src/TimeLockMerkleDropH04.sol";
import {Create2Factory} from "./LaunchRehearsal.t.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTree} from "./utils/MerkleTree.sol";

contract TimeLockMerkleDropH04BoundariesTest is DropFixture {
    /// @dev ETH at the predicted address predates receive(). Follow that same
    /// balance across both claim boundaries, a failed sweep and a successful one.
    function test_prefundedFactoryDeploymentThroughExpiry() public {
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT - 1);
        Create2Factory factory = new Create2Factory();
        bytes memory code = type(Drop).creationCode;
        bytes32 salt = keccak256("TLMD04");
        address predicted = vm.computeCreate2Address(salt, keccak256(code), address(factory));
        vm.deal(predicted, 1 wei);
        Drop vault = Drop(payable(factory.deploy(code, salt)));
        assertEq(address(vault), predicted);
        assertEq(vault.owner(), LAUNCH_OWNER);
        assertEq(predicted.balance, 1 wei);

        bytes32[] memory proof = _noProof();
        address first = _account(255);
        address payable last = payable(_account(256));
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        vm.prank(first);
        vault.claim(255, PRODUCTION_ROOT, proof);

        vm.warp(UNLOCK_AT);
        vm.prank(first);
        vault.claim(255, PRODUCTION_ROOT, proof);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        vm.prank(last);
        vault.claim(255, ~PRODUCTION_ROOT, proof);

        vm.warp(EXPIRES_AT - 1);
        vm.prank(last);
        vault.claim(256, PRODUCTION_ROOT, proof);
        vm.expectRevert(Drop.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        vault.sweepAfterExpiry(last);
        assertEq(predicted.balance, 1 wei);
        assertEq(last.balance, 0);

        vm.warp(EXPIRES_AT);
        // Expiry takes priority even when both the index and proof would fail.
        vm.expectRevert(Drop.DropExpired.selector);
        vault.claim(255, ~PRODUCTION_ROOT, proof);
        vm.expectRevert(Drop.NotOwner.selector);
        vm.prank(address(factory), LAUNCH_OWNER);
        vault.sweepAfterExpiry(last);
        vm.prank(LAUNCH_OWNER);
        vault.sweepAfterExpiry(last);
        assertEq(predicted.balance, 0);
        assertEq(last.balance, 1 wei);
        assertEq(vault.totalSupply(), 0);
        _checkRecord(vault, 255, first, PRODUCTION_ROOT, UNLOCK_AT);
        _checkRecord(vault, 256, last, PRODUCTION_ROOT, EXPIRES_AT - 1);
    }

    function test_fillingTheFinalBitmapWordPreservesEveryRecord() public {
        uint256 last = type(uint256).max;
        bytes32[] memory proof = _noProof();
        for (uint256 i; i < 256; ++i) {
            uint256 index = last - i;
            vm.warp(UNLOCK_AT + i);
            assertFalse(drop.isClaimed(index));
            vm.prank(_account(index));
            drop.claim(index, PRODUCTION_ROOT, proof);
        }

        // The bitmap follows ReentrancyGuard's status at slot zero.
        bytes32 slot = keccak256(abi.encode(last / 256, uint256(1)));
        assertEq(uint256(vm.load(address(drop), slot)), type(uint256).max);
        for (uint256 i; i < 256; ++i) {
            _checkRecord(drop, last - i, _account(last - i), PRODUCTION_ROOT, UNLOCK_AT + i);
        }
        _checkRecord(drop, last - 256, address(0), bytes32(0), 0);
        _checkRecord(drop, 0, address(0), bytes32(0), 0);
    }

    /// @dev A timestamp reduced to uint64 before checking it would reopen the drop.
    function testFuzz_lateDeploymentCannotReopenWindow(uint192 epoch, uint256 time) public {
        uint256 inWindow = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp((bound(epoch, 1, type(uint192).max) << 64) | inWindow);
        Drop late = new Drop();
        assertFalse(late.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        late.claim(0, PRODUCTION_ROOT, _noProof());
        _checkRecord(late, 0, address(0), bytes32(0), 0);

        vm.deal(address(late), 1 wei);
        vm.prank(LAUNCH_OWNER);
        late.sweepAfterExpiry(payable(_account(0)));
        assertEq(_account(0).balance, 1 wei);
    }

    /// @dev Construct a path without materializing an exponentially large tree.
    /// Only the root in the existing test fixture is substituted.
    function testFuzz_oneBadBitAtAnyProofLevel(uint256 index, uint256 depth, uint256 level, uint8 bit) public {
        depth = bound(depth, 1, 256);
        level = bound(level, 0, depth - 1);
        address caller = _account(index);
        bytes32 leaf = _leaf(index, caller);
        bytes32[] memory proof = new bytes32[](depth);
        bytes32 root = leaf;
        for (uint256 i; i < depth; ++i) {
            proof[i] = keccak256(abi.encode(leaf, i));
            root = MerkleTree.hashPair(root, proof[i]);
        }
        Drop tree = _deployWithRoot(root);
        vm.warp(UNLOCK_AT);
        bytes32 mask = bytes32(uint256(1) << bit);
        proof[level] ^= mask;
        assertFalse(tree.verifyLeaf(leaf, proof));
        vm.expectRevert(Drop.InvalidProof.selector);
        vm.prank(caller);
        tree.claim(index, leaf, proof);
        _checkRecord(tree, index, address(0), bytes32(0), 0);

        proof[level] ^= mask;
        assertTrue(tree.verifyLeaf(leaf, proof));
        vm.warp(EXPIRES_AT - 1);
        vm.recordLogs();
        vm.prank(caller);
        tree.claim(index, leaf, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "exactly one claim event");
        assertEq(logs[0].emitter, address(tree));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(4)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(caller))));
        assertEq(logs[0].data, abi.encode(leaf, uint64(EXPIRES_AT - 1)));
        _checkRecord(tree, index, caller, leaf, EXPIRES_AT - 1);
    }

    function _checkRecord(Drop vault, uint256 index, address caller, bytes32 leaf, uint256 time) private view {
        assertEq(vault.isClaimed(index), time != 0);
        (address claimant, bytes32 recorded, uint64 claimedAt) = vault.claimRecord(index);
        assertEq(claimant, caller);
        assertEq(recorded, leaf);
        assertEq(claimedAt, time);
    }
}
