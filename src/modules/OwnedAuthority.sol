// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IAuthorityModule} from "../interfaces/IAuthorityModule.sol";

/// @notice Multi-tenant authority adapter: one deployment serves many cores, each with
///         its own owner (EOA, multisig, or contract). A core claims its owner slot at
///         construction; the claim is keyed by msg.sender, so a deterministic address
///         cannot be front-run by another caller.
contract OwnedAuthority is IAuthorityModule {
    error InvalidOwner();
    error CoreAlreadyClaimed(address core);
    error CoreNotClaimed(address core);

    mapping(address core => address owner) public ownerOf;

    /// @dev Called by a core during construction or rotation (the caller IS the core's
    ///      address, even before the code is stored, because CREATE/CREATE2 fixes it
    ///      upfront). The payload is abi-encoded with the owner address.
    function claim(bytes calldata data) external {
        address owner_ = data.length == 0 ? address(0) : abi.decode(data, (address));
        if (owner_ == address(0)) revert InvalidOwner();
        if (ownerOf[msg.sender] != address(0)) revert CoreAlreadyClaimed(msg.sender);
        ownerOf[msg.sender] = owner_;
    }

    /// @dev The owner-fee base: fees go to the core's single defined recipient — its owner.
    function feeRecipient(address core) external view returns (address) {
        return ownerOf[core];
    }

    function isAuthorized(address core, address caller, bytes4, bytes calldata) external view returns (bool) {
        address owner = ownerOf[core];
        if (owner == address(0)) revert CoreNotClaimed(core);
        return caller == owner;
    }
}
