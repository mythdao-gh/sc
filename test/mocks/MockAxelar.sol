// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

/// @notice ERC-7786 gateway mock that speaks the Axelar adapter read API, for e2e UI tests.
contract MockAxelarAdapter {
    function supportsAttribute(bytes4) external pure returns (bool) {
        return true;
    }

    function getAxelarChain(bytes memory) external pure returns (string memory) {
        return "anvil-remote";
    }

    function getRemoteGateway(bytes memory) external view returns (bytes memory) {
        return abi.encodePacked(address(this));
    }

    function sendMessage(bytes calldata, bytes calldata, bytes[] calldata) external payable returns (bytes32) {
        return bytes32(0);
    }
}

/// @notice Records native gas payments so e2e tests can observe them.
contract MockGasService {
    event GasPayment(
        address indexed sender,
        string destinationChain,
        string destinationContractAddress,
        bytes payload,
        address refundAddress,
        uint256 amount
    );

    function payNativeGasForContractCall(
        address sender,
        string calldata destinationChain,
        string calldata destinationContractAddress,
        bytes calldata payload,
        address refundAddress
    ) external payable {
        emit GasPayment(sender, destinationChain, destinationContractAddress, payload, refundAddress, msg.value);
    }
}
