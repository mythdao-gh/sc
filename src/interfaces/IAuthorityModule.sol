// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

/// @notice Authorization seam for the modular token core. The core delegates every
///         administrative decision to this module, so ownership can be an EOA, a
///         multisig, a governance contract, or a null module for permissionless mode.
interface IAuthorityModule {
    /// @return True when `caller` may invoke the core function identified by `selector`.
    function isAuthorized(address caller, bytes4 selector) external view returns (bool);
}
