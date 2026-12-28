// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH04} from "../src/TimeLockMerkleDropH04.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTree} from "./utils/MerkleTree.sol";

/// @notice Drives the drop through time with claims, deposits and sweep attempts from every kind of caller.
contract DropHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_664_400;
    uint256 internal constant EXPIRES_AT = 1_798_750_800;
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH04 public immutable DROP;
    bytes32[] internal leaves;

    // Ghost state.
    uint256[] public claimedIndices;
    mapping(uint256 index => address claimant) public ghostClaimant;
    mapping(uint256 index => bytes32 leaf) public ghostLeaf;
    mapping(uint256 index => uint256 time) public ghostTime;
    uint256 public deposited;
    uint256 public swept;
    bool public claimedOutsideWindow;
    bool public claimedTwice;
    bool public claimedWithBadProof;
    bool public claimedWithEmptyProof;
    bool public sweptToVault;
    bool public sweptBeforeExpiry;
    bool public sweptByNonOwner;
    uint256 public successfulClaims;
    uint256 public successfulSweeps;

    constructor(TimeLockMerkleDropH04 drop_, bytes32[] memory leaves_) {
        DROP = drop_;
        leaves = leaves_;
    }

    function claimedCount() external view returns (uint256) {
        return claimedIndices.length;
    }

    function warp(uint256 step) external {
        vm.warp(block.timestamp + bound(step, 1, 10 hours));
    }

    function claimValid(uint256 indexSeed, uint256 position, address caller) external {
        // A small index space so that duplicates are attempted often.
        uint256 index = bound(indexSeed, 0, 600);
        position = bound(position, 0, leaves.length - 1);
        bool wasClaimed = DROP.isClaimed(index);
        vm.prank(caller);
        try DROP.claim(index, leaves[position], MerkleTree.proof(leaves, position)) {
            if (block.timestamp < UNLOCK_AT || block.timestamp >= EXPIRES_AT) claimedOutsideWindow = true;
            if (wasClaimed) claimedTwice = true;
            ++successfulClaims;
            claimedIndices.push(index);
            ghostClaimant[index] = caller;
            ghostLeaf[index] = leaves[position];
            ghostTime[index] = block.timestamp;
        } catch {}
    }

    function claimInvalid(uint256 index, bytes32 leaf, bytes32 sibling, address caller) external {
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = sibling;
        if (DROP.verifyLeaf(leaf, proof)) return;
        vm.prank(caller);
        try DROP.claim(index, leaf, proof) {
            claimedWithBadProof = true;
        } catch {}
    }

    /// @dev The public root, or any other word, with no proof at all.
    function claimWithEmptyProof(uint256 index, bytes32 leaf, bool useRoot, address caller) external {
        if (useRoot) leaf = DROP.MERKLE_ROOT();
        vm.prank(caller);
        try DROP.claim(index, leaf, new bytes32[](0)) {
            claimedWithEmptyProof = true;
        } catch {}
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 1, 10 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(DROP).call{value: amount}("");
        require(ok, "deposit failed");
        deposited += amount;
    }

    function sweepAsOwner(uint256 recipientSeed) external {
        address payable to = payable(address(uint160(bound(recipientSeed, 0x1000, 0x2000))));
        uint256 balance = address(DROP).balance;
        vm.prank(LAUNCH_OWNER);
        try DROP.sweepAfterExpiry(to) {
            if (block.timestamp < EXPIRES_AT) sweptBeforeExpiry = true;
            swept += balance;
            ++successfulSweeps;
        } catch {}
    }

    /// @dev A sweep that names the vault as recipient would log a movement that did not happen.
    function sweepToVault() external {
        vm.prank(LAUNCH_OWNER);
        try DROP.sweepAfterExpiry(payable(address(DROP))) {
            sweptToVault = true;
        } catch {}
    }

    function sweepAsStranger(address caller, address payable to) external {
        if (caller == LAUNCH_OWNER) return;
        uint256 balance = address(DROP).balance;
        vm.prank(caller);
        try DROP.sweepAfterExpiry(to) {
            sweptByNonOwner = true;
            swept += balance;
        } catch {}
    }
}

contract TimeLockMerkleDropH04InvariantTest is DropFixture {
    DropHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new DropHandler(fixture, fixtureLeaves);
        // Start shortly before unlock so that runs cross both boundaries.
        vm.warp(UNLOCK_AT - 6 hours);
        targetContract(address(handler));
    }

    /// @dev The handler's success paths are real: driven by hand it records a claim and a sweep.
    function test_handler_reachesClaimsAndSweeps() public {
        handler.claimValid(7, 2, address(0xA11CE));
        assertEq(handler.successfulClaims(), 0, "no claim six hours before unlock");
        handler.deposit(1 ether);
        handler.sweepAsOwner(0);
        assertEq(handler.successfulSweeps(), 0, "no sweep before expiry");

        vm.warp(UNLOCK_AT);
        handler.claimWithEmptyProof(7, bytes32(0), true, address(0xBAD));
        assertFalse(handler.claimedWithEmptyProof(), "the root with no proof records nothing");
        assertFalse(fixture.isClaimed(7));
        handler.claimValid(7, 2, address(0xA11CE));
        handler.claimValid(7, 3, address(0xB0B));
        assertEq(handler.successfulClaims(), 1, "one claim for one index");
        assertEq(handler.claimedCount(), 1);

        vm.warp(EXPIRES_AT);
        handler.claimValid(8, 2, address(0xA11CE));
        assertEq(handler.successfulClaims(), 1, "no claim at expiry");
        handler.sweepAsStranger(address(0xB0B), payable(address(0xB0B)));
        assertEq(handler.swept(), 0);
        handler.sweepToVault();
        assertFalse(handler.sweptToVault(), "the vault is not a recipient");
        assertEq(address(fixture).balance, handler.deposited());
        handler.sweepAsOwner(0);
        assertEq(handler.successfulSweeps(), 1);
        assertEq(handler.swept(), handler.deposited());
        assertEq(address(fixture).balance, 0);
    }

    function invariant_neverATokenAndConstantsNeverMove() public view {
        assertEq(fixture.totalSupply(), 0);
        assertEq(fixture.symbol(), "TLMD04");
        assertEq(fixture.DROP_HOUR(), 4);
        assertEq(fixture.UNLOCK_AT(), UNLOCK_AT);
        assertEq(fixture.EXPIRES_AT(), EXPIRES_AT);
        assertEq(fixture.MERKLE_ROOT(), fixtureRoot);
        assertEq(fixture.owner(), LAUNCH_OWNER);
    }

    function invariant_claimsOnlyInWindowOnceAndWithValidProof() public view {
        assertFalse(handler.claimedOutsideWindow(), "a claim succeeded outside the window");
        assertFalse(handler.claimedTwice(), "an index was claimed twice");
        assertFalse(handler.claimedWithBadProof(), "a claim succeeded with an invalid proof");
        assertFalse(handler.claimedWithEmptyProof(), "a claim succeeded with an empty proof");
        if (block.timestamp < UNLOCK_AT) assertEq(handler.claimedCount(), 0, "claims before unlock");
    }

    function invariant_everyRecordedClaimIsPermanentAndExact() public view {
        uint256 count = handler.claimedCount();
        for (uint256 i; i < count; ++i) {
            uint256 index = handler.claimedIndices(i);
            assertTrue(fixture.isClaimed(index));
            (address claimant, bytes32 leaf, uint64 claimedAt) = fixture.claimRecord(index);
            assertEq(claimant, handler.ghostClaimant(index));
            assertEq(leaf, handler.ghostLeaf(index));
            assertEq(uint256(claimedAt), handler.ghostTime(index));
            assertGe(uint256(claimedAt), UNLOCK_AT);
            assertLt(uint256(claimedAt), EXPIRES_AT);
        }
    }

    function invariant_ethOnlyLeavesThroughOwnerSweepAfterExpiry() public view {
        assertEq(address(fixture).balance, handler.deposited() - handler.swept(), "conservation");
        assertFalse(handler.sweptBeforeExpiry(), "swept before expiry");
        assertFalse(handler.sweptByNonOwner(), "swept by a non-owner");
        assertFalse(handler.sweptToVault(), "a sweep to the vault itself succeeded");
        if (block.timestamp < EXPIRES_AT) assertEq(handler.swept(), 0, "nothing leaves before expiry");
    }
}
