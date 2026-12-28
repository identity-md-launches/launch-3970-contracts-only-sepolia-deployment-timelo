// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {TimeLockMerkleDropH04} from "../src/TimeLockMerkleDropH04.sol";

/// @notice Reviewable reference deployment for a local or manual rehearsal.
/// @dev The launch itself deploys the contract from its built bytecode through the project factory;
/// this script is not part of that path. It reads no environment variable and takes no configuration:
/// the contract has no constructor arguments and its owner is a constant, so the result is the same
/// whoever runs it.
contract Deploy is Script {
    uint256 internal constant SEPOLIA_CHAIN_ID = 11_155_111;

    error WrongChain(uint256 expected, uint256 actual);

    function run() external returns (TimeLockMerkleDropH04 drop) {
        if (block.chainid != SEPOLIA_CHAIN_ID) revert WrongChain(SEPOLIA_CHAIN_ID, block.chainid);
        vm.startBroadcast();
        drop = deploy();
        vm.stopBroadcast();
    }

    /// @notice The whole deployment: one contract, no arguments, no value.
    function deploy() public returns (TimeLockMerkleDropH04) {
        return new TimeLockMerkleDropH04();
    }
}
