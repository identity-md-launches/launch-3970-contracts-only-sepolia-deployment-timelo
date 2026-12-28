# TimeLockMerkleDropH04 (TLMD04)

Hour 04 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
*"Hour 04 — Apollonian Gasket: Curvature (-1, 2, 2, 3) Flips Without Breaking"*.

A single standalone contract for a contracts-only launch on Sepolia. It is a **non-token, time-locked
Merkle claim vault**: during one 24-hour window, anyone who presents a `(leaf, proof)` pair with a
non-empty proof that verifies against a fixed Merkle root has that claim recorded on chain. A claim is a record and an event. Nothing
is minted, nothing is paid out, no fee is taken.

| | |
|---|---|
| Contract | `TimeLockMerkleDropH04` (`src/TimeLockMerkleDropH04.sol`) |
| Chain | Sepolia, chain id 11155111 |
| Constructor arguments | none |
| Token, pool, distributor | none |
| Pausable / upgradeable / proxy | no / no / no |
| Fees | none |

## Deployment parameters

All of them are compile-time constants. There is nothing to configure at or after deployment.

| Constant | Value | Meaning |
|---|---|---|
| `DROP_HOUR` | `4` | which of the 24 hourly drops this is |
| `UNLOCK_AT` | `1798664400` | 2026-12-30T21:00:00Z, first second a claim succeeds |
| `EXPIRES_AT` | `1798750800` | 2026-12-31T21:00:00Z, first second a claim no longer succeeds |
| window | `86400` s | `EXPIRES_AT - UNLOCK_AT`, exactly 24 hours, half-open `[UNLOCK_AT, EXPIRES_AT)` |
| `MERKLE_ROOT` | `0xa60e6c46735eff088421362b7d444a61f60137f376ed539c892e4377558a168a` | root every claim is verified against |
| `OWNER` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` | the launch owner; the only account that may sweep |
| `symbol()` | `"TLMD04"` | |
| `totalSupply()` | `0` | always |

The launch manifest entry for this contract is the contract name with an empty `constructorArgs` list.
No `launch.json` is part of this repository: the manifest step writes it.

## Interface

Views

- `symbol()` → `"TLMD04"`; `totalSupply()` → `0`.
- `DROP_HOUR()`, `UNLOCK_AT()`, `EXPIRES_AT()`, `MERKLE_ROOT()`, `OWNER()`, `owner()`.
- `isWindowOpen()` → `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT`.
- `isClaimed(uint256 index)` → whether the index holds a claim (packed bitmap, 256 indices per word).
- `claimRecord(uint256 index)` → `(address claimant, bytes32 leaf, uint64 claimedAt)`, all zero if unclaimed.
- `verifyLeaf(bytes32 leaf, bytes32[] proof)` → OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`.
  Independent of time and of what has been claimed. It is exactly that library check, so it answers
  `true` for `(MERKLE_ROOT, [])`; `claim` is stricter and refuses an empty proof.

`claim(uint256 index, bytes32 leaf, bytes32[] proof)` — checks, in this order:

1. `block.timestamp < UNLOCK_AT` → `NotYetUnlocked()`
2. `block.timestamp >= EXPIRES_AT` → `DropExpired()`
3. index already claimed → `AlreadyClaimed()`
4. `proof` is empty, or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false → `InvalidProof()`

then sets the index's bit, stores `(msg.sender, leaf, uint64(block.timestamp))` and emits
`DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt)`.
It is not payable, makes no external call and moves no value.

`sweepAfterExpiry(address payable to)` — sends the vault's whole native ETH balance to `to`.

- caller is not `OWNER` → `NotOwner()`
- `block.timestamp < EXPIRES_AT` → `NotYetExpired()`
- `to == address(0)` → `ZeroRecipient()`
- `to` is the vault itself → `SelfRecipient()` (its own `receive` would take the ETH straight back, so
  the call would log a sweep and move nothing)
- balance is zero → `NothingToSweep()`
- recipient refuses the ETH → `SweepFailed()` (nothing is lost; the owner names another recipient)

It is `nonReentrant` (OpenZeppelin `ReentrancyGuard`) and emits `SweptAfterExpiry(to, amount)`.

`receive()` accepts native ETH at any time and emits `NativeReceived(from, amount)`. There is no
fallback: calls with unknown calldata revert.

## Administrative powers and trust

- The owner has exactly one power: after `EXPIRES_AT`, move whatever native ETH the vault holds.
- The owner cannot claim early, late, twice or without a proof, cannot change the root or the window,
  cannot pause, upgrade or destroy the contract, and cannot touch claim records.
- The owner is a constant. It **cannot be transferred or renounced**. This is deliberate: the brief asks
  for zero constructor arguments and no admin beyond the sweep, and the launch deploys through a factory,
  so neither `msg.sender` (the factory) nor `tx.origin` (the launch wallet) may become the owner.
- The deployer, whoever it is, has no rights at all.

## Assumptions

- **Funding is optional.** The drop works with a zero balance. ETH sent to the vault is not distributed
  to claimants by anything in this contract; it waits for the owner's sweep after expiry.
- **`leaf` is opaque to the contract.** The brief fixes the check as `MerkleProof.verify(proof,
  MERKLE_ROOT, leaf)` with the leaf supplied by the caller, and gives the root but not the leaf encoding.
  The contract therefore does not derive the leaf from `index` or `msg.sender`.
- **The tree has at least two leaves.** `claim` refuses an empty proof, because the root is public and
  `MerkleProof.verify` with no siblings only compares the leaf with the root. Every leaf of a tree with
  two or more leaves has at least one sibling, so no holder is affected. A tree with a single leaf would
  be unclaimable: its only leaf is the root and its only proof is the empty one. The brief does not
  state the number of leaves; a 24-drop series with a Merkle root per hour is taken to have several.
  **The requester must confirm this against the published tree before launch** (see "Before the launch").
- **Sorted-pair keccak256 tree.** `MerkleProof.verify` hashes each pair in sorted order. The tree behind
  `MERKLE_ROOT` must have been built that way (as OpenZeppelin's `merkle-tree` library does).
- **Timestamps.** The window is measured with `block.timestamp`. A block proposer can shift it by a few
  seconds, which matters only for a claim sent in the very first or very last seconds of the window.
- **Chosen values.** No number in the brief was left open, so none was chosen here. The owner address is
  the launch's: the launch terms this work was built to name `0x293a101c65a367263141e0f354f1c6fcd190cef3`
  as the owner, and with zero constructor arguments it has to be a constant rather than a manifest
  argument. Whoever admits the launch should compare the constant with the launch's owner record once
  more, since it cannot be changed after deployment.

## Known properties of the specified design

These follow from the behaviour the brief specifies. They are covered by tests named
`..._documentedProperty` and are listed so that nobody relies on a guarantee the contract does not give.

1. **Index and caller are not bound to the leaf on chain.** Any account holding a valid `(leaf, proof)`
   can record it under any free index, and the same leaf can be recorded under several indices. A proof
   seen in the mempool can be copied. Because the index space is the whole `uint256` range, nobody can
   be shut out: a claimant whose intended index was taken can still claim under another one. If the leaf
   preimage commits to an index and an account, whoever reads the records must check that the recorded
   `index` and `claimant` match the leaf, and ignore records that do not.
2. **An inner node of the tree verifies with the upper part of a published proof.** That is how
   `MerkleProof.verify` works for every tree whose leaves and inner nodes are not told apart on chain.
   `claim` refuses the simplest case, the public root with an empty proof, which needs no knowledge of
   the tree at all. It cannot refuse the others: that takes either the fixed depth of the tree or the
   leaf derived on chain from its preimage, and the brief gives neither. Unlike the root, an inner node
   is not known to an outsider until proofs are published or used. Consumers of `DropClaimed` and
   `claimRecord` must accept only leaves that belong to the published leaf set. `verifyLeaf` is the
   plain library check and still answers `true` for `(MERKLE_ROOT, [])`.
3. **A claim carries no value**, so none of the above moves funds. What is at stake is only what an
   off-chain reader concludes from the records, which is why points 1 and 2 are that reader's checks.

## Operational responsibilities

Before the launch

- Deploy before `UNLOCK_AT` (2026-12-30T21:00:00Z) if the full 24 hours are wanted. The constructor never
  looks at the clock: deployed during the window the contract works for what is left of it, deployed
  after `EXPIRES_AT` it deploys fine and no claim can ever succeed.
- Check `MERKLE_ROOT` against the tree that will be published. It cannot be changed afterwards.
- Check that this tree has **two or more leaves**. With a single leaf nobody could claim (see
  "Assumptions"), and nothing can be changed after deployment.

During the window

- Publish the leaves and proofs to the participants; the contract stores neither.
- Claimants must claim inside `[UNLOCK_AT, EXPIRES_AT)`. There is no extension and no late claim.

After launch

- There is no setting to set: the contract has no setter and no outside dependency.
- If ETH was sent to the vault, the owner (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`) calls
  `sweepAfterExpiry(to)` at or after `EXPIRES_AT`. ETH that arrives later can be swept the same way.
- If the owner's key is lost, ETH in the vault stays there for good. Do not fund the vault from an
  exchange or with more than the drop needs.
- Explorer verification, if wanted, is the deployer's step: solc 0.8.26, optimizer on with 200 runs,
  EVM version cancun, `bytecode_hash = "none"`, no constructor arguments.

## Compiler

`foundry.toml` pins `solc = "0.8.26"`, the version the launch's own deployment checks are written for
(they declare `pragma solidity 0.8.26` and cannot be compiled by a project pinned to anything else).
The brief names Solidity 0.8.24: the sources declare `pragma solidity ^0.8.24` and use nothing newer,
and the whole suite also builds and passes with 0.8.24 (`forge test --use 0.8.24`). If the deployed
bytecode must come from 0.8.24 itself, changing the one `solc` line is all it takes.

Other settings: optimizer on, 200 runs; `evm_version = "cancun"`; `bytecode_hash = "none"` so the
build is reproducible without the metadata hash; no `ffi`, no filesystem permissions.

## Layout

```
src/TimeLockMerkleDropH04.sol              the contract
script/Deploy.s.sol                        reference deployment (no environment, Sepolia only)
test/TimeLockMerkleDropH04.t.sol           constants, window, claim paths, bitmap, fuzz
test/TimeLockMerkleDropH04.Sweep.t.sol     ETH custody, sweep gating, reentrancy
test/TimeLockMerkleDropH04.Invariant.t.sol stateful invariants across the whole timeline
test/LaunchRehearsal.t.sol                 factory-style CREATE2 deployment, bytecode checks, script
test/utils/                                fixture, test Merkle tree
lib/forge-std                              v1.9.7, vendored as plain files
lib/openzeppelin-contracts                 v5.4.0 `contracts/` (mocks removed), vendored as plain files
```

## Tests

```
forge build
forge test
forge fmt --check
```

The tests read no environment variable, need no network and pass in any order.

How the fixed root is tested. The leaves behind `MERKLE_ROOT` are not in this repository, so:

- constants, time gating, every refusal and the sweep are exercised on the contract **exactly as built**.
  The one pair that can be formed for it without the leaf data, `(MERKLE_ROOT, [])`, is refused by
  `claim`, so no claim can be recorded on that instance in a test;
- every successful claim, the bitmap and real multi-level proofs are exercised on the **same runtime
  bytecode with only the 32-byte root replaced** (`vm.etch`) by the root of a tree built in the test. The fixture refuses to run unless the
  root was found as a `PUSH32` operand and the patched contract reports and enforces the new root.

What is proven, with `vm.warp` at the exact boundaries:

- `claim` reverts `NotYetUnlocked` at `UNLOCK_AT - 1`, succeeds at `UNLOCK_AT` and at `EXPIRES_AT - 1`,
  reverts `AlreadyClaimed` on a duplicate (same or different caller, same or different valid leaf), and
  reverts `DropExpired` at `EXPIRES_AT` and at any later time;
- `InvalidProof` for a foreign leaf, a neighbour's proof, an empty, truncated, extended or bit-flipped
  proof, and for arbitrary fuzzed input; the order of the four checks;
- `InvalidProof` for the public root with an empty proof: on the contract as built at `UNLOCK_AT` and at
  `EXPIRES_AT - 1`, for any index, caller and leaf (fuzz), with no record and no event left behind, and
  the holder of an index still claiming it afterwards; a single-leaf tree cannot be claimed;
- the event's topics and data, the stored record, `msg.sender` (not `tx.origin`) as claimant;
- the bitmap at word boundaries and at `type(uint256).max`, and that it is in fact packed;
- `sweepAfterExpiry`: reverts at `EXPIRES_AT - 1` and at every earlier time, succeeds at `EXPIRES_AT`,
  reverts for every non-owner at every time (the deployer included), zero recipient, empty vault,
  the vault itself as recipient (for any caller, time and balance), refusing recipient, a nested sweep
  stopped by the reentrancy guard, a recipient that tries to claim;
- the constructor at every phase and at fuzzed timestamps and deployers;
- invariants over random sequences of warps, claims, deposits and sweeps: claims only inside the
  window, once per index, only with a valid proof and never with an empty one; records permanent and
  exact; ETH conserved and leaving only through the owner's sweep after expiry, never "to" the vault
  itself; `totalSupply()` always 0;
- the launch shape: CREATE2 from the creation code with no arguments, runtime under EIP-170, no
  `DELEGATECALL`, `CALLCODE` or `SELFDESTRUCT`, no unlinked library, owner neither factory nor origin.

## Security notes

- The only external call is the ETH transfer at the end of `sweepAfterExpiry`, after all checks and the
  event, under `nonReentrant`. `claim` calls nothing.
- No `selfdestruct`, no `delegatecall`, no assembly, no `tx.origin`, no `abi.encodePacked`, no token
  transfers, no loops over user-sized data other than the proof the caller pays for.
- Library functions used (`MerkleProof.verify`) are internal, so the bytecode needs no linking.
- Tools run here: `forge build` with Foundry's built-in linter, `forge test` (unit, fuzz, invariant),
  `forge fmt --check`. Slither and Mythril were not available and were not run.
- Passing tests are not an audit. An independent review before release is still advisable.
