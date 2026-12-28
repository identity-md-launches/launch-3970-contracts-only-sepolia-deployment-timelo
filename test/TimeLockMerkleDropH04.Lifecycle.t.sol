// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH04 as Drop} from "../src/TimeLockMerkleDropH04.sol";
import {DropFixture, RejectingReceiver} from "./utils/DropFixture.sol";
import {MerkleTree} from "./utils/MerkleTree.sol";

/// @dev Model the drop (production runtime, root swapped for a known tree) with a fixed amount of ETH in circulation.
/// Expected balances and first claims follow the inputs, independently of call success.
contract LifecycleHandler is Test {
    Drop private immutable VAULT;
    uint256 private immutable OPEN;
    uint256 private immutable END;
    bytes32 private immutable ROOT;
    address private immutable REJECTING = address(new RejectingReceiver());

    bytes32[] private leaves;
    address[3] private actors;
    mapping(address => uint256) private balances;
    // Keep the domain small so that the fuzzer revisits occupied indices.
    uint256[6] private indices = [uint256(0), 1, 255, 256, 257, type(uint256).max];
    mapping(uint256 => address) private firstCaller;
    mapping(uint256 => bytes32) private firstLeaf;
    mapping(uint256 => uint256) private firstTime;

    bool public wrongStatus;
    bool public wrongReturnData;

    constructor(Drop vault, address[3] memory accounts, bytes32[] memory leaves_) {
        VAULT = vault;
        OPEN = vault.UNLOCK_AT();
        END = vault.EXPIRES_AT();
        ROOT = vault.MERKLE_ROOT();
        actors = accounts;
        leaves = leaves_;
        for (uint256 i; i < actors.length; ++i) {
            balances[actors[i]] = 1 ether;
            vm.deal(actors[i], 1 ether);
        }
    }

    /// @dev Visit each boundary exactly, leaving several steps for claims before expiry.
    function advance(uint256 seed) external {
        uint256 t = block.timestamp;
        if (t < OPEN) {
            vm.warp(OPEN);
        } else if (t < END - 1) {
            uint256 next = t + bound(seed, 3 hours, 8 hours);
            vm.warp(next < END ? next : END - 1);
        } else if (t == END - 1) {
            vm.warp(END);
        } else {
            vm.warp(t + bound(seed, 1, 365 days));
        }
    }

    function deposit(uint256 who, uint256 amount) external {
        address sender = actors[who % actors.length];
        amount = bound(amount, 0, balances[sender]);
        balances[sender] -= amount;
        balances[address(VAULT)] += amount;
        _call(sender, amount, "", bytes4(0));
    }

    /// @dev An invalid claim is either the public root with no proof, which `verifyLeaf` accepts and
    /// `claim` must not, or a foreign leaf with a member's proof.
    function claim(uint256 who, uint256 indexSeed, uint256 position, bool valid) external {
        address sender = actors[who % actors.length];
        uint256 index = indices[indexSeed % indices.length];
        position %= leaves.length;
        bytes32 leaf = leaves[position];
        bytes32[] memory proof = MerkleTree.proof(leaves, position);
        if (!valid && position % 2 == 0) {
            leaf = ROOT;
            proof = new bytes32[](0);
        } else if (!valid) {
            leaf = ~leaf;
        }
        bytes4 error;
        if (block.timestamp < OPEN) {
            error = Drop.NotYetUnlocked.selector;
        } else if (block.timestamp >= END) {
            error = Drop.DropExpired.selector;
        } else if (firstTime[index] != 0) {
            error = Drop.AlreadyClaimed.selector;
        } else if (!valid) {
            error = Drop.InvalidProof.selector;
        } else {
            firstCaller[index] = sender;
            firstLeaf[index] = leaf;
            firstTime[index] = block.timestamp;
        }
        _call(sender, 0, abi.encodeCall(VAULT.claim, (index, leaf, proof)), error);
    }

    function sweep(uint256 who, uint256 destination) external {
        address sender = actors[who % actors.length];
        address[6] memory recipients = [actors[0], actors[1], actors[2], REJECTING, address(0), address(VAULT)];
        address to = recipients[destination % recipients.length];
        uint256 held = balances[address(VAULT)];
        bytes4 error;
        if (sender != actors[0]) {
            error = Drop.NotOwner.selector;
        } else if (block.timestamp < END) {
            error = Drop.NotYetExpired.selector;
        } else if (to == address(0)) {
            error = Drop.ZeroRecipient.selector;
        } else if (to == address(VAULT)) {
            error = Drop.SelfRecipient.selector;
        } else if (held == 0) {
            error = Drop.NothingToSweep.selector;
        } else if (to == REJECTING) {
            error = Drop.SweepFailed.selector;
        } else {
            balances[address(VAULT)] = 0;
            balances[to] += held;
        }
        _call(sender, 0, abi.encodeCall(VAULT.sweepAfterExpiry, (payable(to))), error);
    }

    // Handler reverts can be discarded by the invariant runner. Preserve mismatches
    // for the invariant itself, including an unexpected revert on a valid operation.
    function _call(address sender, uint256 value, bytes memory data, bytes4 error) private {
        vm.prank(sender);
        (bool ok, bytes memory result) = address(VAULT).call{value: value}(data);
        if (ok != (error == bytes4(0))) wrongStatus = true;
        bytes memory expected = error == bytes4(0) ? bytes("") : abi.encodeWithSelector(error);
        if (keccak256(result) != keccak256(expected)) wrongReturnData = true;
    }

    function checkBalances() external view {
        assertEq(address(VAULT).balance, balances[address(VAULT)], "vault balance");
        for (uint256 i; i < actors.length; ++i) {
            assertEq(actors[i].balance, balances[actors[i]], "actor balance");
        }
        assertEq(REJECTING.balance, 0, "failed payment");
    }

    function checkRecords() external view {
        for (uint256 i; i < indices.length; ++i) {
            uint256 index = indices[i];
            bool used = firstTime[index] != 0;
            assertEq(VAULT.isClaimed(index), used, "bitmap");
            (address claimant, bytes32 leaf, uint64 claimedAt) = VAULT.claimRecord(index);
            assertEq(claimant, firstCaller[index], "claimant");
            assertEq(leaf, firstLeaf[index], "leaf");
            assertEq(claimedAt, firstTime[index], "timestamp");
        }
    }
}

/// forge-config: default.invariant.runs = 128
contract TimeLockMerkleDropH04LifecycleTest is DropFixture {
    LifecycleHandler private handler;

    function setUp() public override {
        super.setUp();
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT - 1);
        handler = new LifecycleHandler(fixture, [LAUNCH_OWNER, _account(0), _account(1)], fixtureLeaves);
        targetContract(address(handler));
    }

    function test_claimSurvivesRejectedPaymentAndRecycledDeposits() public {
        handler.deposit(1, 1 ether);
        handler.advance(0);
        handler.claim(1, 5, 0, false); // the root with no proof
        handler.claim(1, 5, 1, false); // a foreign leaf
        assertFalse(fixture.isClaimed(type(uint256).max));
        handler.claim(2, 5, 6, true);
        handler.claim(1, 5, 0, true); // too late: the index is taken
        assertTrue(fixture.isClaimed(type(uint256).max));

        vm.warp(EXPIRES_AT);
        handler.sweep(0, 3); // refusing recipient
        handler.sweep(0, 5); // the vault itself
        assertEq(address(fixture).balance, 1 ether);
        handler.sweep(0, 2);
        assertEq(_account(1).balance, 2 ether);
        handler.deposit(2, 2 ether);
        handler.sweep(0, 0);
        assertEq(LAUNCH_OWNER.balance, 3 ether);
        invariant_callsSucceedOrReturnTheExactError();
        invariant_onlyTheIntendedRecipientGetsTheFullSweep();
        invariant_allIndicesMatchTheFirstValidClaimOrRemainEmpty();
    }

    function invariant_callsSucceedOrReturnTheExactError() public view {
        assertFalse(handler.wrongStatus(), "unexpected success or revert");
        assertFalse(handler.wrongReturnData(), "unexpected return data or error");
    }

    function invariant_onlyTheIntendedRecipientGetsTheFullSweep() public view {
        handler.checkBalances();
        assertEq(fixture.totalSupply(), 0);
    }

    function invariant_allIndicesMatchTheFirstValidClaimOrRemainEmpty() public view {
        handler.checkRecords();
        assertEq(fixture.isWindowOpen(), block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT);
    }

    /// @dev After any history the owner can still recover every remaining wei.
    function afterInvariant() public {
        if (block.timestamp < EXPIRES_AT) vm.warp(EXPIRES_AT);
        handler.sweep(0, 1);
        invariant_callsSucceedOrReturnTheExactError();
        handler.checkBalances();
        assertEq(address(fixture).balance, 0);
        handler.checkRecords();
    }
}
