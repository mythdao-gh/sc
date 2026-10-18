// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IAuthorityModule} from "../interfaces/IAuthorityModule.sol";

/// @notice The permissionless authority: authorizes nothing for any core, forever.
///         Pointing a core's authority here is the renunciation handoff; it cannot be
///         reversed because no caller can ever pass this module's check.
contract NullAuthority is IAuthorityModule {
    /// @dev Marker so UIs and indexers can label permissionless deployments honestly,
    ///      independent of how this module was deployed.
    function isNullAuthority() external pure returns (bool) {
        return true;
    }

    /// @dev Permissionless mode has no fee recipient: the core burns fees, so their
    ///      value accrues to every holder proportionally.
    function feeRecipient(address) external pure returns (address) {
        return address(0);
    }

    function isAuthorized(address, address, bytes4, bytes calldata) external pure returns (bool) {
        return false;
    }
}
