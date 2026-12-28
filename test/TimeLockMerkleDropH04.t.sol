// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH04} from "../src/TimeLockMerkleDropH04.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTree} from "./utils/MerkleTree.sol";

/// @notice Constants, views, the time window and every `claim` path.
contract TimeLockMerkleDropH04Test is DropFixture {
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    // ---------------------------------------------------------------------------------------------
    // Deployment and constants
    // ---------------------------------------------------------------------------------------------

    function test_constants_matchTheBrief() public view {
        assertEq(drop.DROP_HOUR(), 4, "DROP_HOUR");
        assertEq(drop.UNLOCK_AT(), 1_798_664_400, "UNLOCK_AT");
        assertEq(drop.EXPIRES_AT(), 1_798_750_800, "EXPIRES_AT");
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 86_400, "window is exactly 24 hours");
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 24 hours, "window is exactly 24 hours");
        assertEq(drop.MERKLE_ROOT(), 0xa60e6c46735eff088421362b7d444a61f60137f376ed539c892e4377558a168a, "MERKLE_ROOT");
        assertEq(drop.symbol(), "TLMD04", "symbol");
        assertEq(drop.totalSupply(), 0, "totalSupply");
    }

    function test_owner_isTheLaunchOwnerAndNeverTheDeployer() public view {
        assertEq(drop.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3, "owner");
        assertEq(drop.OWNER(), drop.owner(), "OWNER and owner() agree");
        assertTrue(drop.owner() != address(this), "deployer must not own the drop");
        assertTrue(drop.owner() != tx.origin, "tx.origin must not own the drop");
        assertTrue(drop.owner() != address(0), "owner must be set");
    }

    function test_deployment_holdsNoEthAndNoClaims() public view {
        assertEq(address(drop).balance, 0);
        assertFalse(drop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    /// @dev The constructor must never revert on `block.timestamp`: before, inside and after the window.
    function test_constructor_deploysAtEveryPhase() public {
        uint256[7] memory times =
            [uint256(0), 1, UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT, type(uint64).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH04 fresh = new TimeLockMerkleDropH04();
            assertEq(fresh.MERKLE_ROOT(), PRODUCTION_ROOT);
            assertEq(fresh.owner(), LAUNCH_OWNER);
        }
    }

    function testFuzz_constructor_neverRevertsOnTimestamp(uint256 timestamp, address deployer) public {
        vm.assume(deployer != address(0));
        vm.warp(timestamp);
        vm.prank(deployer);
        TimeLockMerkleDropH04 fresh = new TimeLockMerkleDropH04();
        assertEq(fresh.owner(), LAUNCH_OWNER, "owner does not depend on who deploys");
        assertEq(fresh.totalSupply(), 0);
        assertEq(fresh.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    // ---------------------------------------------------------------------------------------------
    // isWindowOpen
    // ---------------------------------------------------------------------------------------------

    function test_isWindowOpen_boundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(drop.isWindowOpen(), "closed one second before unlock");
        vm.warp(UNLOCK_AT);
        assertTrue(drop.isWindowOpen(), "open at unlock");
        vm.warp(UNLOCK_AT + 12 hours);
        assertTrue(drop.isWindowOpen(), "open mid-window");
        vm.warp(EXPIRES_AT - 1);
        assertTrue(drop.isWindowOpen(), "open in the last second");
        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen(), "closed at expiry");
        vm.warp(EXPIRES_AT + 365 days);
        assertFalse(drop.isWindowOpen(), "stays closed");
    }

    function testFuzz_isWindowOpen_matchesDefinition(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    // ---------------------------------------------------------------------------------------------
    // verifyLeaf
    // ---------------------------------------------------------------------------------------------

    function test_verifyLeaf_acceptsEveryFixtureLeaf() public view {
        for (uint256 i; i < FIXTURE_LEAVES; ++i) {
            assertTrue(fixture.verifyLeaf(fixtureLeaves[i], _proof(i)), "fixture leaf must verify");
        }
    }

    function test_verifyLeaf_rejectsWrongLeafWrongProofAndOtherLeafsProof() public view {
        assertFalse(fixture.verifyLeaf(_leaf(0, alice), _proof(0)), "leaf for another account");
        assertFalse(fixture.verifyLeaf(fixtureLeaves[0], _proof(1)), "proof of a different leaf");
        assertFalse(fixture.verifyLeaf(fixtureLeaves[0], _noProof()), "missing proof");
        assertFalse(fixture.verifyLeaf(bytes32(0), _noProof()), "zero leaf");
    }

    function test_verifyLeaf_isIndependentOfTimeAndClaims() public {
        bytes32[] memory proof = _proof(2);
        vm.warp(1);
        assertTrue(fixture.verifyLeaf(fixtureLeaves[2], proof), "before unlock");
        vm.warp(UNLOCK_AT);
        fixture.claim(2, fixtureLeaves[2], proof);
        assertTrue(fixture.verifyLeaf(fixtureLeaves[2], proof), "after being claimed");
        vm.warp(EXPIRES_AT + 1);
        assertTrue(fixture.verifyLeaf(fixtureLeaves[2], proof), "after expiry");
    }

    /// @dev Property of `MerkleProof.verify`, which the brief fixes as the check of `verifyLeaf`: the
    /// root itself with an empty proof verifies, on the production contract too. `claim` does not accept
    /// that pair (see the tests below). See README, "Known properties".
    function test_verifyLeaf_rootWithEmptyProofVerifies_documentedProperty() public view {
        assertTrue(drop.verifyLeaf(PRODUCTION_ROOT, _noProof()));
        assertTrue(fixture.verifyLeaf(fixtureRoot, _noProof()));
    }

    function testFuzz_verifyLeaf_rejectsArbitraryInput(bytes32 leaf, bytes32[] memory proof) public view {
        vm.assume(proof.length <= 16);
        bytes32 computed = leaf;
        for (uint256 i; i < proof.length; ++i) {
            computed = MerkleTree.hashPair(computed, proof[i]);
        }
        assertEq(drop.verifyLeaf(leaf, proof), computed == PRODUCTION_ROOT, "production root");
        assertEq(fixture.verifyLeaf(leaf, proof), computed == fixtureRoot, "fixture root");
    }

    // ---------------------------------------------------------------------------------------------
    // claim: the window, on the contract exactly as built. No valid pair can be formed for the
    // production root without the requester's leaves, so only refusals can be shown here; the valid
    // claims at both ends of the window follow below on the same runtime with the root swapped.
    // ---------------------------------------------------------------------------------------------

    function test_production_claim_revertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetUnlocked.selector);
        drop.claim(0, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(0));
    }

    /// @dev The public root with no proof is the one pair anybody can form without the tree. It must not
    /// record a claim, at either end of the window, for any caller.
    function test_production_claim_refusesRootWithEmptyProofAtUnlock() public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(0, PRODUCTION_ROOT, _noProof());
        _assertNoRecord(drop, 0);
    }

    function test_production_claim_refusesRootWithEmptyProofInLastSecond() public {
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(77, PRODUCTION_ROOT, _noProof());
        _assertNoRecord(drop, 77);
    }

    function test_production_claim_rootWithEmptyProofCannotSquatIndices() public {
        vm.warp(UNLOCK_AT);
        vm.recordLogs();
        for (uint256 i; i < 24; ++i) {
            vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
            vm.prank(bob);
            drop.claim(i, PRODUCTION_ROOT, _noProof());
        }
        for (uint256 i; i < 24; ++i) {
            _assertNoRecord(drop, i);
        }
        assertEq(vm.getRecordedLogs().length, 0, "no DropClaimed for a non-member");
    }

    function testFuzz_production_claim_refusesEmptyProofForAnyLeaf(
        uint256 index,
        bytes32 leaf,
        address caller,
        uint256 time
    ) public {
        vm.warp(bound(time, UNLOCK_AT, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(caller);
        drop.claim(index, leaf, _noProof());
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(caller);
        drop.claim(index, PRODUCTION_ROOT, _noProof());
        _assertNoRecord(drop, index);
    }

    function test_production_claim_revertsAtExpiry() public {
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        drop.claim(0, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(0));
    }

    function test_production_claim_revertsOnInvalidProof() public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        drop.claim(0, fixtureLeaves[0], _proof(0));
        assertFalse(drop.isClaimed(0));
    }

    // ---------------------------------------------------------------------------------------------
    // claim: the window, with real multi-level proofs
    // ---------------------------------------------------------------------------------------------

    function test_claim_revertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetUnlocked.selector);
        vm.prank(_account(0));
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        assertFalse(fixture.isClaimed(0));
    }

    function test_claim_succeedsAtUnlock() public {
        vm.warp(UNLOCK_AT);
        vm.expectEmit(true, true, true, true, address(fixture));
        emit DropClaimed(4, 0, _account(0), fixtureLeaves[0], uint64(UNLOCK_AT));
        vm.prank(_account(0));
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        _assertRecord(fixture, 0, _account(0), fixtureLeaves[0], UNLOCK_AT);
    }

    function test_claim_succeedsInLastSecond() public {
        vm.warp(EXPIRES_AT - 1);
        vm.expectEmit(true, true, true, true, address(fixture));
        emit DropClaimed(4, 6, _account(6), fixtureLeaves[6], uint64(EXPIRES_AT - 1));
        vm.prank(_account(6));
        fixture.claim(6, fixtureLeaves[6], _proof(6));
        _assertRecord(fixture, 6, _account(6), fixtureLeaves[6], EXPIRES_AT - 1);
    }

    function test_claim_revertsAtExpiry() public {
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        vm.prank(_account(0));
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        assertFalse(fixture.isClaimed(0));
    }

    function test_claim_revertsLongAfterExpiry() public {
        vm.warp(EXPIRES_AT + 3650 days);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        fixture.claim(0, fixtureLeaves[0], _proof(0));
    }

    function test_claim_revertsOnDuplicate_sameCallerAndOtherCaller() public {
        vm.warp(UNLOCK_AT + 1 hours);
        bytes32[] memory proof = _proof(3);
        vm.prank(_account(3));
        fixture.claim(3, fixtureLeaves[3], proof);

        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        vm.prank(_account(3));
        fixture.claim(3, fixtureLeaves[3], proof);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        vm.prank(bob);
        fixture.claim(3, fixtureLeaves[3], proof);

        _assertRecord(fixture, 3, _account(3), fixtureLeaves[3], UNLOCK_AT + 1 hours);
    }

    function test_claim_duplicateWithADifferentValidLeafCannotOverwrite() public {
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        fixture.claim(1, fixtureLeaves[1], _proof(1));
        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        vm.prank(bob);
        fixture.claim(1, fixtureLeaves[2], _proof(2));
        _assertRecord(fixture, 1, alice, fixtureLeaves[1], UNLOCK_AT);
    }

    function test_claim_everyFixtureLeafOnce() public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < FIXTURE_LEAVES; ++i) {
            vm.warp(UNLOCK_AT + i * 3 hours);
            vm.prank(_account(i));
            fixture.claim(i, fixtureLeaves[i], _proof(i));
        }
        for (uint256 i; i < FIXTURE_LEAVES; ++i) {
            _assertRecord(fixture, i, _account(i), fixtureLeaves[i], UNLOCK_AT + i * 3 hours);
        }
        assertFalse(fixture.isClaimed(FIXTURE_LEAVES), "next index untouched");
    }

    // ---------------------------------------------------------------------------------------------
    // claim: invalid proofs
    // ---------------------------------------------------------------------------------------------

    function test_claim_revertsOnInvalidProof_variants() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory good = _proof(4);
        assertGt(good.length, 1, "fixture proof must have several levels");

        // A leaf that is not in the tree.
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, _leaf(4, alice), good);

        // The right leaf with the proof of its neighbour.
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, fixtureLeaves[4], _proof(5));

        // No proof at all.
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, fixtureLeaves[4], _noProof());

        // One level missing.
        bytes32[] memory truncated = new bytes32[](good.length - 1);
        for (uint256 i; i < truncated.length; ++i) {
            truncated[i] = good[i];
        }
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, fixtureLeaves[4], truncated);

        // One level too many.
        bytes32[] memory extended = new bytes32[](good.length + 1);
        for (uint256 i; i < good.length; ++i) {
            extended[i] = good[i];
        }
        extended[good.length] = keccak256("extra");
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, fixtureLeaves[4], extended);

        // Each sibling corrupted by a single bit, in turn.
        for (uint256 i; i < good.length; ++i) {
            bytes32[] memory corrupted = _proof(4);
            corrupted[i] = corrupted[i] ^ bytes32(uint256(1));
            vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
            fixture.claim(4, fixtureLeaves[4], corrupted);
        }

        // The production root means nothing to the fixture, and the fixture root nothing to production.
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, PRODUCTION_ROOT, _noProof());
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        drop.claim(4, fixtureRoot, _noProof());

        // Each contract's own root with no proof: `verifyLeaf` is true, `claim` refuses all the same.
        assertTrue(fixture.verifyLeaf(fixtureRoot, _noProof()));
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(4, fixtureRoot, _noProof());
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        drop.claim(4, PRODUCTION_ROOT, _noProof());

        // Nothing above left a trace, and the valid proof still works.
        assertFalse(fixture.isClaimed(4));
        fixture.claim(4, fixtureLeaves[4], good);
        assertTrue(fixture.isClaimed(4));
    }

    function testFuzz_claim_revertsOnArbitraryProof(uint256 index, bytes32 leaf, bytes32[] memory proof, uint256 time)
        public
    {
        vm.assume(proof.length <= 16);
        vm.assume(!fixture.verifyLeaf(leaf, proof));
        vm.warp(bound(time, UNLOCK_AT, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        fixture.claim(index, leaf, proof);
        assertFalse(fixture.isClaimed(index));
    }

    /// @dev The scenario of the review: an outsider tries to take a holder's index with the public root.
    /// It is refused, and the holder then records the leaf under the index it was issued for.
    function test_claim_rootWithEmptyProofCannotDisplaceAHolder() public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(bob);
        fixture.claim(1, fixtureRoot, _noProof());
        _assertNoRecord(fixture, 1);

        vm.prank(_account(1));
        fixture.claim(1, fixtureLeaves[1], _proof(1));
        _assertRecord(fixture, 1, _account(1), fixtureLeaves[1], UNLOCK_AT);
    }

    function testFuzz_claim_refusesEmptyProofWhateverTheLeaf(uint256 index, bytes32 leaf, address caller, uint256 time)
        public
    {
        vm.warp(bound(time, UNLOCK_AT, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(caller);
        fixture.claim(index, leaf, _noProof());
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(caller);
        fixture.claim(index, fixtureRoot, _noProof());
        _assertNoRecord(fixture, index);
    }

    /// @dev What the empty-proof rule does not cover, pinned so that nobody assumes otherwise: an inner
    /// node together with the upper part of a published proof still verifies, because the contract is
    /// given neither the depth of the tree nor the leaf encoding. See README, "Known properties".
    function test_claim_innerNodeWithUpperProofStillVerifies_documentedProperty() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory full = _proof(0);
        assertGt(full.length, 1, "fixture proof must have several levels");
        bytes32 inner = MerkleTree.hashPair(fixtureLeaves[0], full[0]);
        bytes32[] memory upper = new bytes32[](full.length - 1);
        for (uint256 i; i < upper.length; ++i) {
            upper[i] = full[i + 1];
        }
        vm.prank(bob);
        fixture.claim(3000, inner, upper);
        _assertRecord(fixture, 3000, bob, inner, UNLOCK_AT);
    }

    // ---------------------------------------------------------------------------------------------
    // claim: order of the checks
    // ---------------------------------------------------------------------------------------------

    function test_claim_timeChecksComeBeforeProofAndDuplicateChecks() public {
        // Before unlock even a worthless proof answers NotYetUnlocked.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetUnlocked.selector);
        fixture.claim(0, bytes32(0), _noProof());

        vm.warp(UNLOCK_AT);
        fixture.claim(0, fixtureLeaves[0], _proof(0));

        // A claimed index answers AlreadyClaimed before the proof is looked at.
        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        fixture.claim(0, bytes32(0), _noProof());

        // After expiry everything answers DropExpired: claimed index, bad proof, good proof.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        fixture.claim(1, bytes32(0), _noProof());
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        fixture.claim(1, fixtureLeaves[1], _proof(1));
    }

    // ---------------------------------------------------------------------------------------------
    // claim: who and what is recorded
    // ---------------------------------------------------------------------------------------------

    function test_claim_recordsMsgSenderNotTxOrigin() public {
        vm.warp(UNLOCK_AT);
        vm.prank(alice, bob);
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        _assertRecord(fixture, 0, alice, fixtureLeaves[0], UNLOCK_AT);
    }

    function test_claim_isNotPayable() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(fixture).call{value: 1}(abi.encodeCall(fixture.claim, (0, fixtureLeaves[0], _proof(0))));
        assertFalse(ok, "claim must refuse value");
        assertFalse(fixture.isClaimed(0));
        assertEq(address(fixture).balance, 0);
    }

    function test_claim_movesNoEth() public {
        vm.deal(address(fixture), 3 ether);
        vm.warp(UNLOCK_AT);
        uint256 before = alice.balance;
        vm.prank(alice);
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        assertEq(address(fixture).balance, 3 ether, "vault balance untouched by a claim");
        assertEq(alice.balance, before, "claimant receives nothing");
        assertEq(fixture.totalSupply(), 0);
    }

    /// @dev The contract treats `leaf` as opaque: it is not bound on chain to `index` or to the caller.
    /// Documented in the README; binding them is the job of whoever built the tree and reads the records.
    function test_claim_indexAndCallerAreNotBoundToLeaf_documentedProperty() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        vm.prank(alice);
        fixture.claim(1000, fixtureLeaves[0], proof);
        vm.prank(bob);
        fixture.claim(2000, fixtureLeaves[0], proof);
        _assertRecord(fixture, 1000, alice, fixtureLeaves[0], UNLOCK_AT);
        _assertRecord(fixture, 2000, bob, fixtureLeaves[0], UNLOCK_AT);
        assertFalse(fixture.isClaimed(0));
    }

    // ---------------------------------------------------------------------------------------------
    // Packed bitmap
    // ---------------------------------------------------------------------------------------------

    function test_bitmap_wordBoundariesAndExtremes() public {
        vm.warp(UNLOCK_AT);
        uint256[8] memory indices = [uint256(0), 1, 255, 256, 257, 511, type(uint256).max - 1, type(uint256).max];
        for (uint256 i; i < indices.length; ++i) {
            for (uint256 j = i; j < indices.length; ++j) {
                assertFalse(fixture.isClaimed(indices[j]), "not yet claimed");
            }
            fixture.claim(indices[i], fixtureLeaves[0], _proof(0));
            for (uint256 j; j <= i; ++j) {
                assertTrue(fixture.isClaimed(indices[j]), "claimed stays claimed");
            }
        }
        assertFalse(fixture.isClaimed(2), "neighbour bit untouched");
        assertFalse(fixture.isClaimed(254), "neighbour bit untouched");
        assertFalse(fixture.isClaimed(258), "neighbour bit untouched");
        assertFalse(fixture.isClaimed(512), "neighbour word untouched");
        assertFalse(fixture.isClaimed(type(uint256).max - 2), "neighbour bit untouched");
    }

    /// @dev Storage layout: slot 0 is the reentrancy status, slot 1 the bitmap mapping. Index `i` lives
    /// in word `i >> 8` at bit `i & 0xff`, so 256 consecutive indices share a single storage word.
    function test_bitmap_isActuallyPacked() public {
        vm.warp(UNLOCK_AT);
        bytes32 word0 = keccak256(abi.encode(uint256(0), uint256(1)));
        bytes32 word1 = keccak256(abi.encode(uint256(1), uint256(1)));
        assertEq(uint256(vm.load(address(fixture), word0)), 0);

        fixture.claim(0, fixtureLeaves[0], _proof(0));
        assertEq(uint256(vm.load(address(fixture), word0)), 1, "bit 0");
        fixture.claim(1, fixtureLeaves[0], _proof(0));
        assertEq(uint256(vm.load(address(fixture), word0)), 3, "bits 0 and 1 share the word");
        fixture.claim(255, fixtureLeaves[0], _proof(0));
        assertEq(uint256(vm.load(address(fixture), word0)), 3 | (1 << 255), "bit 255 is the top of the same word");
        assertEq(uint256(vm.load(address(fixture), word1)), 0, "next word still empty");
        fixture.claim(256, fixtureLeaves[0], _proof(0));
        assertEq(uint256(vm.load(address(fixture), word1)), 1, "index 256 opens the next word");
        assertEq(uint256(vm.load(address(fixture), word0)), 3 | (1 << 255), "first word unchanged");
    }

    function testFuzz_bitmap_claimsAreIndependent(uint256 a, uint256 b) public {
        vm.assume(a != b);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        fixture.claim(a, fixtureLeaves[0], _proof(0));
        assertTrue(fixture.isClaimed(a));
        assertFalse(fixture.isClaimed(b), "another index is unaffected");
        (address none,,) = fixture.claimRecord(b);
        assertEq(none, address(0));

        vm.prank(bob);
        fixture.claim(b, fixtureLeaves[0], _proof(0));
        _assertRecord(fixture, a, alice, fixtureLeaves[0], UNLOCK_AT);
        _assertRecord(fixture, b, bob, fixtureLeaves[0], UNLOCK_AT);

        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        fixture.claim(a, fixtureLeaves[0], _proof(0));
        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        fixture.claim(b, fixtureLeaves[0], _proof(0));
    }

    // ---------------------------------------------------------------------------------------------
    // Fuzz: time
    // ---------------------------------------------------------------------------------------------

    function testFuzz_claim_revertsAnyTimeBeforeUnlock(uint256 time, uint256 index, uint256 position) public {
        time = bound(time, 0, UNLOCK_AT - 1);
        position = bound(position, 0, FIXTURE_LEAVES - 1);
        vm.warp(time);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetUnlocked.selector);
        fixture.claim(index, fixtureLeaves[position], _proof(position));
        assertFalse(fixture.isClaimed(index));
    }

    function testFuzz_claim_revertsAnyTimeFromExpiry(uint256 time, uint256 index, uint256 position) public {
        time = bound(time, EXPIRES_AT, type(uint256).max);
        position = bound(position, 0, FIXTURE_LEAVES - 1);
        vm.warp(time);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        fixture.claim(index, fixtureLeaves[position], _proof(position));
        assertFalse(fixture.isClaimed(index));
    }

    function testFuzz_claim_succeedsAnyTimeInWindow(uint256 time, uint256 index, uint256 position, address caller)
        public
    {
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        position = bound(position, 0, FIXTURE_LEAVES - 1);
        vm.warp(time);

        vm.expectEmit(true, true, true, true, address(fixture));
        emit DropClaimed(4, index, caller, fixtureLeaves[position], uint64(time));
        vm.prank(caller);
        fixture.claim(index, fixtureLeaves[position], _proof(position));
        _assertRecord(fixture, index, caller, fixtureLeaves[position], time);

        // Still inside the window, or after it: the index never opens again.
        vm.warp(bound(time + 1, time, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        fixture.claim(index, fixtureLeaves[position], _proof(position));
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        fixture.claim(index, fixtureLeaves[position], _proof(position));
        _assertRecord(fixture, index, caller, fixtureLeaves[position], time);
    }

    /// @dev Trees of every small size from two leaves up, including odd ones.
    function testFuzz_claim_anyLeafOfAnyTree(uint256 size, uint256 position, uint256 wrong, uint256 time) public {
        size = bound(size, 2, 40);
        position = bound(position, 0, size - 1);
        bytes32[] memory leaves = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            leaves[i] = _leaf(i + 10_000, _account(i + 10_000));
        }
        TimeLockMerkleDropH04 patched = _deployWithRoot(MerkleTree.root(leaves));
        bytes32[] memory proof = MerkleTree.proof(leaves, position);
        vm.warp(bound(time, UNLOCK_AT, EXPIRES_AT - 1));

        assertGt(proof.length, 0, "every leaf of a tree with two or more leaves has a sibling");

        wrong = bound(wrong, 0, size - 1);
        vm.assume(wrong != position);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        patched.claim(position, leaves[wrong], proof);

        bytes32 patchedRoot = patched.MERKLE_ROOT();
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        patched.claim(position, patchedRoot, _noProof());

        assertTrue(patched.verifyLeaf(leaves[position], proof));
        patched.claim(position, leaves[position], proof);
        assertTrue(patched.isClaimed(position));
    }

    /// @dev The stated precondition of the empty-proof rule: the tree must have at least two leaves. The
    /// only leaf of a single-leaf tree is its root, its only proof is the empty one, and it cannot claim.
    function test_claim_singleLeafTreeCannotBeClaimed_documentedProperty() public {
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(10_000, _account(10_000));
        TimeLockMerkleDropH04 patched = _deployWithRoot(MerkleTree.root(leaves));
        bytes32[] memory proof = MerkleTree.proof(leaves, 0);
        assertEq(proof.length, 0);
        assertEq(patched.MERKLE_ROOT(), leaves[0]);
        assertTrue(patched.verifyLeaf(leaves[0], proof));

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(_account(10_000));
        patched.claim(0, leaves[0], proof);
        _assertNoRecord(patched, 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Surface: nothing beyond what the brief lists
    // ---------------------------------------------------------------------------------------------

    function test_surface_noPauseUpgradeMintOrOwnershipFunctions() public {
        string[12] memory absent = [
            "pause()",
            "unpause()",
            "paused()",
            "upgradeTo(address)",
            "upgradeToAndCall(address,bytes)",
            "transferOwnership(address)",
            "renounceOwnership()",
            "mint(address,uint256)",
            "transfer(address,uint256)",
            "setMerkleRoot(bytes32)",
            "sweep(address)",
            "withdraw()"
        ];
        for (uint256 i; i < absent.length; ++i) {
            bytes memory data =
                abi.encodePacked(bytes4(keccak256(bytes(absent[i]))), bytes32(0), bytes32(0), bytes32(0));
            vm.prank(LAUNCH_OWNER);
            (bool ok,) = address(drop).call(data);
            assertFalse(ok, absent[i]);
        }
    }

    function test_surface_unknownCalldataWithValueIsRefused() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1}(hex"deadbeef");
        assertFalse(ok, "there is no payable fallback");
        assertEq(address(drop).balance, 0);
    }

    // ---------------------------------------------------------------------------------------------

    function _assertRecord(
        TimeLockMerkleDropH04 target,
        uint256 index,
        address expectedClaimant,
        bytes32 expectedLeaf,
        uint256 expectedTime
    ) internal view {
        assertTrue(target.isClaimed(index), "isClaimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, expectedClaimant, "claimant");
        assertEq(leaf, expectedLeaf, "leaf");
        assertEq(uint256(claimedAt), expectedTime, "claimedAt");
    }

    function _assertNoRecord(TimeLockMerkleDropH04 target, uint256 index) internal view {
        assertFalse(target.isClaimed(index), "isClaimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, address(0), "claimant");
        assertEq(leaf, bytes32(0), "leaf");
        assertEq(uint256(claimedAt), 0, "claimedAt");
    }
}
