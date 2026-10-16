// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

/// @notice Minimal ERC-7786 source gateway used to exercise cross-chain token paths in tests.
contract MockGateway {
    event MessageSent(bytes32 indexed sendId, bytes recipient, bytes payload);

    function supportsAttribute(bytes4) external pure returns (bool) {
        return true;
    }

    function sendMessage(bytes calldata recipient, bytes calldata payload, bytes[] calldata)
        external
        payable
        returns (bytes32)
    {
        bytes32 sendId = keccak256(abi.encode(recipient, payload, block.timestamp));
        emit MessageSent(sendId, recipient, payload);
        return sendId;
    }
}
