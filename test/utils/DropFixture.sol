// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH04} from "../../src/TimeLockMerkleDropH04.sol";
import {MerkleTree} from "./MerkleTree.sol";

/// @notice Shared scaffolding for the TimeLockMerkleDropH04 tests.
///
/// The production root is a constant whose leaves are not part of this repository, so two instances
/// are used:
/// - `drop`: the contract exactly as built. The only `(leaf, proof)` pair that can be formed for it
///   without the requester's leaf data is the degenerate `(MERKLE_ROOT, [])`. `verifyLeaf` accepts it,
///   as OpenZeppelin's `MerkleProof.verify` does for any root, and `claim` refuses it. So `drop` shows
///   constants, time gating, refusals and the sweep, and no claim can be recorded on it here.
/// - `fixture`: the same runtime bytecode with nothing changed but the 32-byte root, swapped with
///   `vm.etch` for the root of a tree built here. It exercises real multi-level proofs, and with them
///   every successful claim, against the code that ships rather than against a subclass or a copy.
abstract contract DropFixture is Test {
    uint256 internal constant UNLOCK_AT = 1_798_664_400;
    uint256 internal constant EXPIRES_AT = 1_798_750_800;
    bytes32 internal constant PRODUCTION_ROOT = 0xa60e6c46735eff088421362b7d444a61f60137f376ed539c892e4377558a168a;
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    uint256 internal constant FIXTURE_LEAVES = 7;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event NativeReceived(address indexed from, uint256 amount);
    event SweptAfterExpiry(address indexed to, uint256 amount);

    TimeLockMerkleDropH04 internal drop;
    TimeLockMerkleDropH04 internal fixture;
    bytes32[] internal fixtureLeaves;
    bytes32 internal fixtureRoot;

    function setUp() public virtual {
        drop = new TimeLockMerkleDropH04();
        fixtureLeaves = _buildLeaves(FIXTURE_LEAVES);
        fixtureRoot = MerkleTree.root(fixtureLeaves);
        fixture = _deployWithRoot(fixtureRoot);
    }

    /// @dev A leaf as a tree for this drop would plausibly be built: double-hashed (hour, index, account).
    function _leaf(uint256 index, address account) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(uint8(4), index, account))));
    }

    function _account(uint256 index) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("tlmd04.claimant", index)))));
    }

    function _buildLeaves(uint256 count) internal pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            leaves[i] = _leaf(i, _account(i));
        }
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTree.proof(fixtureLeaves, position);
    }

    function _noProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    /// @dev Deploys the production contract, then rewrites every occurrence of its root in the runtime
    /// bytecode. Each occurrence must be the operand of a PUSH32, and the patched contract must report
    /// the new root, otherwise the fixture is not what the tests believe it is and setup fails.
    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH04 patched) {
        patched = new TimeLockMerkleDropH04();
        bytes memory code = address(patched).code;
        uint256 replaced;
        for (uint256 i = 1; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word != PRODUCTION_ROOT) continue;
            require(uint8(code[i - 1]) == 0x7f, "fixture: root is not a PUSH32 operand");
            assembly ("memory-safe") {
                mstore(add(add(code, 32), i), newRoot)
            }
            ++replaced;
            i += 31;
        }
        require(replaced > 0, "fixture: root not found in runtime code");
        vm.etch(address(patched), code);
        require(patched.MERKLE_ROOT() == newRoot, "fixture: root not patched");
        require(patched.verifyLeaf(newRoot, new bytes32[](0)), "fixture: verify does not use patched root");
        require(!patched.verifyLeaf(PRODUCTION_ROOT, new bytes32[](0)), "fixture: old root still accepted");
    }
}

/// @notice Refuses native ETH.
contract RejectingReceiver {
    receive() external payable {
        revert("no thanks");
    }
}

/// @notice Stands in for the owner as a contract that tries to sweep again from inside its `receive`.
/// It records what the nested call answered and then accepts the ETH, so the outer sweep completes.
contract ReenteringOwner {
    TimeLockMerkleDropH04 private immutable DROP;
    bytes4 public nestedError;
    uint256 public nestedAttempts;

    constructor(TimeLockMerkleDropH04 drop_) {
        DROP = drop_;
    }

    receive() external payable {
        ++nestedAttempts;
        try DROP.sweepAfterExpiry(payable(address(this))) {
            nestedError = bytes4(0);
        } catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }

    function sweep() external {
        DROP.sweepAfterExpiry(payable(address(this)));
    }
}

/// @notice A sweep recipient that tries to record a claim while it is being paid.
contract ClaimingReceiver {
    TimeLockMerkleDropH04 private immutable DROP;
    bytes32 private immutable LEAF;
    bytes32[] private proof;
    bytes4 public nestedError;

    constructor(TimeLockMerkleDropH04 drop_, bytes32 leaf_, bytes32[] memory proof_) {
        DROP = drop_;
        LEAF = leaf_;
        proof = proof_;
    }

    receive() external payable {
        try DROP.claim(999, LEAF, proof) {
            nestedError = bytes4(0);
        } catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }
}
