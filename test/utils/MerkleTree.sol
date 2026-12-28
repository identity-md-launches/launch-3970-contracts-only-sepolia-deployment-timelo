// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal sorted-pair keccak256 Merkle tree for tests, compatible with OpenZeppelin `MerkleProof`.
/// @dev A node without a sibling is promoted unchanged to the next layer.
library MerkleTree {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "MerkleTree: no leaves");
        bytes32[] memory layer = leaves;
        while (layer.length > 1) {
            layer = _nextLayer(layer);
        }
        return layer[0];
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory out) {
        require(position < leaves.length, "MerkleTree: no such leaf");
        bytes32[] memory scratch = new bytes32[](256);
        uint256 count;
        bytes32[] memory layer = leaves;
        while (layer.length > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < layer.length) scratch[count++] = layer[sibling];
            position >>= 1;
            layer = _nextLayer(layer);
        }
        out = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = scratch[i];
        }
    }

    function _nextLayer(bytes32[] memory layer) private pure returns (bytes32[] memory next) {
        next = new bytes32[]((layer.length + 1) / 2);
        for (uint256 i; i < layer.length; i += 2) {
            next[i / 2] = i + 1 < layer.length ? hashPair(layer[i], layer[i + 1]) : layer[i];
        }
    }
}
