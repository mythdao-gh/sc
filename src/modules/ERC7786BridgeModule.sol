// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IBridgeCore} from "../interfaces/IBridgeCore.sol";

/// @notice Multi-tenant ERC-7786 bridge: not bound to any core. Sends name their core
///         explicitly; received messages carry the target core in the payload, and each
///         core's own module registry authorizes (or rejects) the bridge's mint/burn.
///         The bridge keeps no per-core registry at all. Link configuration is bridge
///         infrastructure owned by its operator, shared by every tenant.
contract ERC7786BridgeModule is CrosschainLinked {
    error InvalidOperator();
    error BridgeUnauthorized(address caller);
    error MessageAlreadyProcessed(address gateway, bytes32 receiveId);
    error CrosschainFungibleEmptyAddress();

    /// @dev Mirrors BridgeFungible's events, with the tenant core made explicit.
    event CrosschainFungibleTransferSent(
        bytes32 indexed sendId, address indexed core, address indexed from, bytes to, uint256 amount
    );
    event CrosschainFungibleTransferReceived(
        bytes32 indexed receiveId, address indexed core, bytes from, address to, uint256 amount
    );

    address public immutable operator;

    /// @dev Local replay guard on top of the ERC-7786 gateway's own uniqueness guarantee.
    mapping(bytes32 key => bool used) public processedMessages;

    constructor(address operator_, Link[] memory links) CrosschainLinked(links) {
        if (operator_ == address(0)) revert InvalidOperator();
        operator = operator_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.MINT_BURN;
    }

    /// @notice Links are shared infrastructure for all tenants; only the bridge operator
    ///         (its first deployer) may point them at gateways.
    function addChain(address gateway, uint256 chainId) external {
        if (msg.sender != operator) revert BridgeUnauthorized(msg.sender);
        _setLink(gateway, InteroperableAddress.formatEvmV1(chainId, address(this)), true);
    }

    function crosschainTransfer(address core, bytes memory to, uint256 amount) external returns (bytes32) {
        IBridgeCore(core).moduleBurn(msg.sender, amount);
        return _send(core, msg.sender, to, amount);
    }

    /// @dev Allowance-based variant; matches the legacy monolith's crosschainTransferFrom.
    function crosschainTransferFrom(address core, address from, bytes memory to, uint256 amount)
        external
        returns (bytes32)
    {
        IBridgeCore(core).moduleBurnFrom(from, amount);
        return _send(core, from, to, amount);
    }

    /// @dev Same message semantics as BridgeFungible._crosschainTransfer, extended with
    ///      the tenant core so the remote bridge can dispatch without any registry.
    function _send(address core, address from, bytes memory to, uint256 amount) internal returns (bytes32 sendId) {
        (bytes2 chainType, bytes memory chainReference, bytes memory addr) = InteroperableAddress.parseV1(to);
        require(addr.length > 0, CrosschainFungibleEmptyAddress());

        sendId = _sendMessageToCounterpart(
            InteroperableAddress.formatV1(chainType, chainReference, hex""),
            abi.encode(InteroperableAddress.formatEvmV1(block.chainid, from), addr, amount, core),
            new bytes[](0)
        );

        emit CrosschainFungibleTransferSent(sendId, core, from, to, amount);
    }

    function _processMessage(address gateway, bytes32 receiveId, bytes calldata, bytes calldata payload)
        internal
        override
    {
        bytes32 key = keccak256(abi.encode(gateway, receiveId));
        if (processedMessages[key]) revert MessageAlreadyProcessed(gateway, receiveId);
        processedMessages[key] = true;

        (bytes memory from, bytes memory toEvm, uint256 amount, address core) =
            abi.decode(payload, (bytes, bytes, uint256, address));
        address to = address(bytes20(toEvm));
        IBridgeCore(core).moduleMint(to, amount);

        emit CrosschainFungibleTransferReceived(receiveId, core, from, to, amount);
    }
}
