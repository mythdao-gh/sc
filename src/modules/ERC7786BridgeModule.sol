// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {BridgeFungible} from "openzeppelin-contracts/contracts/crosschain/bridges/abstract/BridgeFungible.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IBridgeCore} from "../interfaces/IBridgeCore.sol";

/// @notice Cross-chain transport as a module: gateway links, ERC-7930 encoding, message
///         authorization, and replay protection live here; the core only sees capability-
///         scoped mint and burn calls. Payload semantics match the legacy monolith exactly.
contract ERC7786BridgeModule is BridgeFungible {
    error InvalidCore();
    error BridgeUnauthorized(address caller);
    error MessageAlreadyProcessed(address gateway, bytes32 receiveId);

    IBridgeCore public immutable core;

    /// @dev Local replay guard on top of the ERC-7786 gateway's own uniqueness guarantee.
    mapping(bytes32 key => bool used) public processedMessages;

    constructor(IBridgeCore core_) CrosschainLinked(new Link[](0)) {
        if (address(core_).code.length == 0) revert InvalidCore();
        core = core_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.MINT_BURN;
    }

    /// @notice Link configuration stays authority-gated through the core's authority
    ///         module, so multisig, governance, and permissionless modes all apply here.
    function addChain(address gateway, uint256 chainId) external {
        if (!core.authority().isAuthorized(address(core), msg.sender, msg.sig)) revert BridgeUnauthorized(msg.sender);
        _setLink(gateway, InteroperableAddress.formatEvmV1(chainId, address(this)), true);
    }

    /// @dev Allowance-based variant of {crosschainTransfer}; matches the legacy monolith.
    function crosschainTransferFrom(address from, bytes memory to, uint256 amount) external returns (bytes32) {
        core.moduleBurnFrom(from, amount);
        return _sendAfterBurn(from, to, amount);
    }

    function _crosschainTransfer(address from, bytes memory to, uint256 amount) internal override returns (bytes32) {
        _onSend(from, amount);
        return _sendAfterBurn(from, to, amount);
    }

    /// @dev BridgeFungible._crosschainTransfer with the burn factored out for reuse.
    function _sendAfterBurn(address from, bytes memory to, uint256 amount) internal returns (bytes32 sendId) {
        (bytes2 chainType, bytes memory chainReference, bytes memory addr) = InteroperableAddress.parseV1(to);
        require(addr.length > 0, CrosschainFungibleEmptyAddress());

        sendId = _sendMessageToCounterpart(
            InteroperableAddress.formatV1(chainType, chainReference, hex""),
            abi.encode(InteroperableAddress.formatEvmV1(block.chainid, from), addr, amount),
            new bytes[](0)
        );

        emit CrosschainFungibleTransferSent(sendId, from, to, amount);
    }

    function _onSend(address from, uint256 amount) internal override {
        core.moduleBurn(from, amount);
    }

    function _onReceive(address to, uint256 amount) internal override {
        core.moduleMint(to, amount);
    }

    function _processMessage(address gateway, bytes32 receiveId, bytes calldata sender, bytes calldata payload)
        internal
        override
    {
        bytes32 key = keccak256(abi.encode(gateway, receiveId));
        if (processedMessages[key]) revert MessageAlreadyProcessed(gateway, receiveId);
        processedMessages[key] = true;
        super._processMessage(gateway, receiveId, sender, payload);
    }
}
