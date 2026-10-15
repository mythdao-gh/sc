// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {IAuthorityModule} from "../interfaces/IAuthorityModule.sol";

/// @notice Authority adapter that authorizes exactly one account. The account can be
///         an EOA, a multisig, or any contract; rotation happens at the core through
///         `setAuthority`, so this module stays immutable.
contract OwnedAuthority is IAuthorityModule {
    error InvalidOwner();

    address public immutable owner;

    constructor(address owner_) {
        if (owner_ == address(0)) revert InvalidOwner();
        owner = owner_;
    }

    function isAuthorized(address caller, bytes4) external view returns (bool) {
        return caller == owner;
    }
}
