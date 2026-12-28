// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH04} from "../src/TimeLockMerkleDropH04.sol";
import {DropFixture, RejectingReceiver, ReenteringOwner, ClaimingReceiver} from "./utils/DropFixture.sol";

/// @notice Native ETH custody and the owner's post-expiry sweep, on the contract exactly as built
/// (and, where a recorded claim is needed, on the same runtime with only the root swapped).
contract TimeLockMerkleDropH04SweepTest is DropFixture {
    address internal funder = makeAddr("funder");
    address payable internal treasury = payable(makeAddr("treasury"));
    address internal stranger = makeAddr("stranger");

    function setUp() public override {
        super.setUp();
        vm.deal(funder, 100 ether);
    }

    function _fund(uint256 amount) internal {
        vm.prank(funder);
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok, "funding failed");
    }

    // ---------------------------------------------------------------------------------------------
    // Receiving ETH
    // ---------------------------------------------------------------------------------------------

    function test_receive_acceptsEthInEveryPhaseAndEmits() public {
        uint256[5] memory times = [uint256(1), UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT + 1];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.expectEmit(true, true, true, true, address(drop));
            emit NativeReceived(funder, 1 ether);
            _fund(1 ether);
        }
        assertEq(address(drop).balance, 5 ether);
    }

    function test_receive_worksWithThe2300GasStipend() public {
        vm.prank(funder);
        payable(address(drop)).transfer(1 ether);
        assertEq(address(drop).balance, 1 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Gating: time
    // ---------------------------------------------------------------------------------------------

    function test_sweep_revertsOneSecondBeforeExpiry() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(address(drop).balance, 2 ether);
    }

    function test_sweep_revertsBeforeUnlockAndDuringWindow() public {
        _fund(2 ether);
        uint256[4] memory times = [uint256(1), UNLOCK_AT - 1, UNLOCK_AT, UNLOCK_AT + 12 hours];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.expectRevert(TimeLockMerkleDropH04.NotYetExpired.selector);
            vm.prank(LAUNCH_OWNER);
            drop.sweepAfterExpiry(treasury);
        }
        assertEq(address(drop).balance, 2 ether);
        assertEq(treasury.balance, 0);
    }

    function test_sweep_succeedsExactlyAtExpiry() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit SweptAfterExpiry(treasury, 2 ether);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(address(drop).balance, 0);
        assertEq(treasury.balance, 2 ether);
    }

    function testFuzz_sweep_revertsAnyTimeBeforeExpiry(uint256 time, uint96 amount) public {
        time = bound(time, 0, EXPIRES_AT - 1);
        amount = uint96(bound(amount, 1, 100 ether));
        _fund(amount);
        vm.warp(time);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(address(drop).balance, amount);
    }

    function testFuzz_sweep_succeedsAnyTimeFromExpiry(uint256 time, uint96 amount) public {
        time = bound(time, EXPIRES_AT, type(uint256).max);
        amount = uint96(bound(amount, 1, 100 ether));
        _fund(amount);
        vm.warp(time);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(address(drop).balance, 0);
        assertEq(treasury.balance, amount, "the whole balance goes to the recipient");
    }

    // ---------------------------------------------------------------------------------------------
    // Gating: caller
    // ---------------------------------------------------------------------------------------------

    function test_sweep_revertsForNonOwnerAfterExpiry() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT + 1);
        vm.expectRevert(TimeLockMerkleDropH04.NotOwner.selector);
        vm.prank(stranger);
        drop.sweepAfterExpiry(payable(stranger));
        assertEq(address(drop).balance, 2 ether);
    }

    function test_sweep_deployerHasNoRights() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT + 1);
        // This test contract deployed `drop`; that gives it nothing.
        vm.expectRevert(TimeLockMerkleDropH04.NotOwner.selector);
        drop.sweepAfterExpiry(payable(address(this)));
        // Nor does being tx.origin while someone else calls.
        vm.expectRevert(TimeLockMerkleDropH04.NotOwner.selector);
        vm.prank(stranger, LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(stranger));
        assertEq(address(drop).balance, 2 ether);
    }

    function testFuzz_sweep_revertsForAnyNonOwnerAtAnyTime(address caller, uint256 time, address payable to) public {
        vm.assume(caller != LAUNCH_OWNER);
        _fund(2 ether);
        vm.warp(time);
        vm.expectRevert(TimeLockMerkleDropH04.NotOwner.selector);
        vm.prank(caller);
        drop.sweepAfterExpiry(to);
        assertEq(address(drop).balance, 2 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Arguments, empty vault, refusing recipient
    // ---------------------------------------------------------------------------------------------

    function test_sweep_revertsForZeroRecipient() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.ZeroRecipient.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(address(0)));
        assertEq(address(drop).balance, 2 ether);
    }

    /// @dev The vault's own `receive` would accept the ETH back: the call would succeed, log a sweep of
    /// the whole balance and move nothing. It is refused, whatever the balance and however often.
    function test_sweep_revertsForTheVaultItselfAsRecipient() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        vm.recordLogs();
        for (uint256 i; i < 2; ++i) {
            vm.expectRevert(TimeLockMerkleDropH04.SelfRecipient.selector);
            vm.prank(LAUNCH_OWNER);
            drop.sweepAfterExpiry(payable(address(drop)));
        }
        assertEq(vm.getRecordedLogs().length, 0, "no SweptAfterExpiry, no NativeReceived");
        assertEq(address(drop).balance, 2 ether);

        // Nothing is blocked: the owner names a real recipient.
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 2 ether);
        assertEq(address(drop).balance, 0);
    }

    function testFuzz_sweep_vaultAsRecipientNeverSucceeds(address caller, uint256 time, uint96 amount) public {
        vm.deal(address(drop), amount);
        vm.warp(time);
        vm.prank(caller);
        (bool ok,) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (payable(address(drop)))));
        assertFalse(ok, "a sweep to the vault itself must never succeed");
        assertEq(address(drop).balance, amount);
    }

    function test_sweep_revertsWhenEmpty() public {
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.NothingToSweep.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
    }

    function test_sweep_secondSweepRevertsUntilFundedAgain() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);

        vm.expectRevert(TimeLockMerkleDropH04.NothingToSweep.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);

        // ETH that arrives after expiry is not stranded: it can be swept as well.
        _fund(1 ether);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 3 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_sweep_revertsAndKeepsFundsWhenRecipientRefuses() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        RejectingReceiver rejecting = new RejectingReceiver();
        vm.expectRevert(TimeLockMerkleDropH04.SweepFailed.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(address(rejecting)));
        assertEq(address(drop).balance, 2 ether, "nothing lost");

        // A refusing recipient blocks nothing: the owner names another one.
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 2 ether);
    }

    function test_sweep_ownerMaySweepToItself() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        uint256 before = LAUNCH_OWNER.balance;
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(LAUNCH_OWNER));
        assertEq(LAUNCH_OWNER.balance - before, 2 ether);
    }

    function test_sweep_isNotPayable() public {
        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        vm.deal(LAUNCH_OWNER, 1 ether);
        vm.prank(LAUNCH_OWNER);
        (bool ok,) = address(drop).call{value: 1}(abi.encodeCall(drop.sweepAfterExpiry, (treasury)));
        assertFalse(ok);
        assertEq(address(drop).balance, 2 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Reentrancy
    // ---------------------------------------------------------------------------------------------

    /// @dev The owner is a fixed address, so the worst case is the owner itself being a contract that
    /// calls back in while it is paid. The guard answers the nested call and the vault pays once.
    function test_sweep_nestedSweepIsStoppedByTheReentrancyGuard() public {
        ReenteringOwner implementation = new ReenteringOwner(drop);
        vm.etch(LAUNCH_OWNER, address(implementation).code);
        ReenteringOwner reentering = ReenteringOwner(payable(LAUNCH_OWNER));

        _fund(2 ether);
        vm.warp(EXPIRES_AT);
        uint256 before = LAUNCH_OWNER.balance;
        reentering.sweep();

        assertEq(reentering.nestedAttempts(), 1, "the recipient did call back in");
        assertEq(reentering.nestedError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector, "guard stopped it");
        assertEq(LAUNCH_OWNER.balance - before, 2 ether, "paid exactly once");
        assertEq(address(drop).balance, 0);
    }

    /// @dev The recipient holds a leaf and a proof that would be accepted inside the window.
    function test_sweep_recipientCannotClaimWhileBeingPaid() public {
        ClaimingReceiver claiming = new ClaimingReceiver(fixture, fixtureLeaves[0], _proof(0));
        vm.deal(address(fixture), 2 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        fixture.sweepAfterExpiry(payable(address(claiming)));
        assertEq(claiming.nestedError(), TimeLockMerkleDropH04.DropExpired.selector);
        assertFalse(fixture.isClaimed(999));
        assertEq(address(claiming).balance, 2 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Sweep and claims do not interfere
    // ---------------------------------------------------------------------------------------------

    function test_sweep_leavesClaimRecordsIntact() public {
        vm.prank(funder);
        (bool funded,) = address(fixture).call{value: 2 ether}("");
        assertTrue(funded, "funding failed");
        vm.warp(UNLOCK_AT + 5);
        vm.prank(stranger);
        fixture.claim(42, fixtureLeaves[2], _proof(2));

        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        fixture.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 2 ether);

        assertTrue(fixture.isClaimed(42));
        (address claimant, bytes32 leaf, uint64 claimedAt) = fixture.claimRecord(42);
        assertEq(claimant, stranger);
        assertEq(leaf, fixtureLeaves[2]);
        assertEq(claimedAt, UNLOCK_AT + 5);
        assertEq(fixture.totalSupply(), 0);
    }

    function test_sweep_ownerHasNoPowerOverClaims() public {
        // The owner claims like anyone else: not early, not late, not twice, not without a proof.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH04.NotYetUnlocked.selector);
        vm.prank(LAUNCH_OWNER);
        fixture.claim(0, fixtureLeaves[0], _proof(0));

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH04.InvalidProof.selector);
        vm.prank(LAUNCH_OWNER);
        fixture.claim(0, fixtureLeaves[0], _noProof());

        vm.prank(stranger);
        fixture.claim(0, fixtureLeaves[0], _proof(0));
        vm.expectRevert(TimeLockMerkleDropH04.AlreadyClaimed.selector);
        vm.prank(LAUNCH_OWNER);
        fixture.claim(0, fixtureLeaves[0], _proof(0));

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH04.DropExpired.selector);
        vm.prank(LAUNCH_OWNER);
        fixture.claim(1, fixtureLeaves[1], _proof(1));
    }
}
