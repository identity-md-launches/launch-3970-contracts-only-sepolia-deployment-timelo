// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH04 as Drop} from "../src/TimeLockMerkleDropH04.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev The refund causes a NativeReceived log inside the sweep. Skipping the
/// receiver would leave the outer SweptAfterExpiry log alone looking correct.
contract RefundingReceiver {
    address payable private treasury;
    bytes4 private nestedError;

    /// @dev When installed at the owner address, make two sweeps in a single transaction.
    function sweepTwice(Drop vault, address payable to) external returns (bytes4) {
        treasury = to;
        vault.sweepAfterExpiry(payable(address(this)));
        vault.sweepAfterExpiry(to);
        return nestedError;
    }

    receive() external payable {
        (bool ok,) = msg.sender.call{value: 1 wei}("");
        require(ok, "refund failed");
        if (treasury != address(0)) {
            try Drop(payable(msg.sender)).sweepAfterExpiry(treasury) {
                revert("nested sweep succeeded");
            } catch (bytes memory reason) {
                nestedError = bytes4(reason);
            }
        }
    }
}

contract TimeLockMerkleDropH04WalletGasTest is DropFixture, WalletGas {
    function test_walletGas_receiveAndSweepWithCallback() public {
        address donor = _account(0);
        address payable recipient = payable(address(new RefundingReceiver()));
        uint256 amount = 1 ether + 1 wei;
        vm.deal(donor, amount);
        vm.warp(EXPIRES_AT - 1);
        assertSameAtWalletGas(donor, address(drop), amount, "");
        vm.prank(donor);
        (bool funded,) = address(drop).call{value: amount}("");
        assertTrue(funded);

        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(LAUNCH_OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (recipient)));

        vm.expectEmit(address(drop));
        emit SweptAfterExpiry(recipient, amount);
        vm.expectEmit(address(drop));
        emit NativeReceived(recipient, 1 wei);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, amount - 1 wei);
        assertEq(address(drop).balance, 1 wei);

        // The guard must allow a fresh sweep, even within the same block.
        assertSameAtWalletGas(LAUNCH_OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(donor))));
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(donor));
        assertEq(donor.balance, 1 wei);
        assertEq(address(drop).balance, 0);
    }

    function test_refundedWeiCanOnlyBeSweptAfterGuardExits() public {
        vm.etch(LAUNCH_OWNER, address(new RefundingReceiver()).code);
        RefundingReceiver owner = RefundingReceiver(payable(LAUNCH_OWNER));
        address payable treasury = payable(_account(0));
        vm.deal(address(drop), 2 wei);
        vm.warp(EXPIRES_AT);

        // The nested and second sweeps have the same sender, recipient and funded balance.
        assertSameAtWalletGas(address(this), address(owner), abi.encodeCall(owner.sweepTwice, (drop, treasury)));
        assertEq(owner.sweepTwice(drop, treasury), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(LAUNCH_OWNER.balance, 1 wei);
        assertEq(treasury.balance, 1 wei);
        assertEq(address(drop).balance, 0);
    }

    function test_walletGas_claimWithFirstAndSubsequentBitsInAWord() public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < 2; ++i) {
            bytes32[] memory proof = _proof(i);
            bytes32 leaf = fixtureLeaves[i];
            assertSameAtWalletGas(_account(i), address(fixture), abi.encodeCall(fixture.claim, (i, leaf, proof)));
            vm.prank(_account(i));
            fixture.claim(i, leaf, proof);
            assertTrue(fixture.isClaimed(i));
        }
    }
}
