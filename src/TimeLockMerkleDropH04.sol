// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH04 (TLMD04)
/// @notice Hour 04 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 04 - Apollonian Gasket: Curvature (-1, 2, 2, 3) Flips Without Breaking".
///
/// A non-token, time-locked Merkle claim vault. A claim is a record, not a transfer: whoever presents a
/// `(leaf, proof)` pair with a non-empty proof that verifies against `MERKLE_ROOT` while the 24-hour window
/// is open has the claim recorded under the `index` they chose. The contract mints nothing, charges nothing and pays nothing out.
///
/// @dev Design constraints, all deliberate:
/// - zero constructor arguments; every parameter is a compile-time constant, and the constructor never
///   reads `block.timestamp`, so deployment succeeds before, during and after the window;
/// - not pausable, not upgradeable, no proxy, no delegatecall, no selfdestruct;
/// - the only privileged function is `sweepAfterExpiry`, and only once `block.timestamp >= EXPIRES_AT`;
/// - `OWNER` is fixed in the bytecode: it cannot be transferred or renounced, and is never the deployer.
contract TimeLockMerkleDropH04 is ReentrancyGuard {
    // ---------------------------------------------------------------------------------------------
    // Constants
    // ---------------------------------------------------------------------------------------------

    /// @notice Which of the 24 hourly drops this contract is.
    uint8 public constant DROP_HOUR = 4;

    /// @notice First second at which `claim` succeeds: 2026-12-30T21:00:00Z.
    uint256 public constant UNLOCK_AT = 1_798_664_400;

    /// @notice First second at which `claim` no longer succeeds: 2026-12-31T21:00:00Z.
    /// @dev Exactly `UNLOCK_AT + 86_400`; the window is the half-open interval `[UNLOCK_AT, EXPIRES_AT)`.
    uint256 public constant EXPIRES_AT = 1_798_750_800;

    /// @notice Root of the Merkle tree every claim is verified against.
    bytes32 public constant MERKLE_ROOT = 0xa60e6c46735eff088421362b7d444a61f60137f376ed539c892e4377558a168a;

    /// @notice The only account that may call `sweepAfterExpiry`. Fixed for the life of the contract.
    /// @dev The launch owner. Deliberately not `msg.sender` (the launch factory) nor `tx.origin` (the
    /// launch wallet), and deliberately a constant rather than a constructor argument.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    // ---------------------------------------------------------------------------------------------
    // Types, storage
    // ---------------------------------------------------------------------------------------------

    /// @dev `claimant` and `claimedAt` share one storage slot; `leaf` takes the second.
    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @dev Packed claim bitmap: word `index >> 8`, bit `index & 0xff`.
    mapping(uint256 wordIndex => uint256 word) private _claimedBitMap;

    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    // ---------------------------------------------------------------------------------------------
    // Events, errors
    // ---------------------------------------------------------------------------------------------

    /// @notice A claim was recorded.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Native ETH was sent to the vault. It stays here until the owner sweeps it after expiry.
    event NativeReceived(address indexed from, uint256 amount);

    /// @notice The owner swept the vault's whole native ETH balance after expiry.
    event SweptAfterExpiry(address indexed to, uint256 amount);

    /// @notice `claim` was called before `UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice `claim` was called at or after `EXPIRES_AT`.
    error DropExpired();
    /// @notice `claim` was called for an index that already holds a claim.
    error AlreadyClaimed();
    /// @notice The proof is empty, or the `(leaf, proof)` pair does not verify against `MERKLE_ROOT`.
    error InvalidProof();
    /// @notice The caller is not `OWNER`.
    error NotOwner();
    /// @notice `sweepAfterExpiry` was called before `EXPIRES_AT`.
    error NotYetExpired();
    /// @notice `sweepAfterExpiry` was given the zero address as recipient.
    error ZeroRecipient();
    /// @notice `sweepAfterExpiry` was given the vault itself as recipient, which would move nothing.
    error SelfRecipient();
    /// @notice `sweepAfterExpiry` was called while the vault holds no native ETH.
    error NothingToSweep();
    /// @notice The recipient of `sweepAfterExpiry` refused the ETH.
    error SweepFailed();

    // ---------------------------------------------------------------------------------------------
    // Native ETH
    // ---------------------------------------------------------------------------------------------

    /// @notice Accepts optional native ETH. Nothing in `claim` pays it out; only `sweepAfterExpiry` moves it.
    receive() external payable {
        emit NativeReceived(msg.sender, msg.value);
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    /// @notice Short identifier of this drop. This is not an ERC-20: there is no token.
    function symbol() external pure returns (string memory) {
        return "TLMD04";
    }

    /// @notice Always zero: this contract mints no token.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The account allowed to call `sweepAfterExpiry`. Same value as `OWNER`.
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice Whether `claim` can currently succeed as far as time is concerned.
    function isWindowOpen() public view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` already holds a claim.
    function isClaimed(uint256 index) public view returns (bool) {
        return (_claimedBitMap[index >> 8] >> (index & 0xff)) & 1 == 1;
    }

    /// @notice The claim recorded under `index`; all zeros when there is none.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `(leaf, proof)` verifies against `MERKLE_ROOT`. Independent of time and of claims.
    /// @dev Exactly OpenZeppelin's check, so `(MERKLE_ROOT, [])` is true here as it is for every root.
    /// `claim` is stricter: it also refuses an empty proof.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    // ---------------------------------------------------------------------------------------------
    // Claim
    // ---------------------------------------------------------------------------------------------

    /// @notice Records a claim of `leaf` under `index` for the caller.
    /// @dev Checks run in this order: `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed`, `InvalidProof`.
    /// Makes no external call and moves no value.
    ///
    /// An empty proof is refused with `InvalidProof`. `MerkleProof.verify` with no siblings only compares
    /// `leaf` with the root, and `MERKLE_ROOT` is public, so without this anyone could record a claim
    /// knowing nothing of the tree. It follows that the tree behind `MERKLE_ROOT` must have at least two
    /// leaves: the only leaf of a single-leaf tree is the root and could never be claimed.
    /// @param index Slot of the claim in the packed bitmap; each index can be claimed once.
    /// @param leaf Leaf hash, exactly as it appears in the Merkle tree.
    /// @param proof Sibling hashes from the leaf up to `MERKLE_ROOT` (sorted-pair keccak256); at least one.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();

        uint256 wordIndex = index >> 8;
        uint256 mask = 1 << (index & 0xff);
        uint256 word = _claimedBitMap[wordIndex];
        if (word & mask != 0) revert AlreadyClaimed();
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        // Casting to uint64 is safe: block.timestamp < EXPIRES_AT < 2**64 was checked above.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitMap[wordIndex] = word | mask;
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        // No external call precedes this: MerkleProof is an internal library, inlined by the compiler.
        // forge-lint: disable-next-line(reentrancy-events)
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    // ---------------------------------------------------------------------------------------------
    // Owner: post-expiry sweep
    // ---------------------------------------------------------------------------------------------

    /// @notice Sends the vault's whole native ETH balance to `to`. Owner only, and only once expired.
    /// @dev Reverts rather than succeeding with nothing done: wrong caller, too early, zero recipient,
    /// the vault itself as recipient (its own `receive` would take the ETH straight back), empty vault,
    /// or a recipient that refuses the ETH. Claim records are untouched.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0)) revert ZeroRecipient();
        if (to == address(this)) revert SelfRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) revert NothingToSweep();

        emit SweptAfterExpiry(to, amount);
        // The only external call of the contract. It comes last, under `nonReentrant`, and sends the
        // whole balance on purpose; all gas is forwarded so that a multisig or other contract can receive.
        // forge-lint: disable-next-line(reentrancy-eth)
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SweepFailed();
    }
}
