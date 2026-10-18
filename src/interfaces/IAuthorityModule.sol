// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

/// @notice Authorization seam for the modular token core. One authority module can serve
///         many cores: every check names the core explicitly, so the module is shared
///         infrastructure rather than per-deployment state.
interface IAuthorityModule {
    /// @param data the full calldata of the call being authorized, so authorities can
    ///        enforce richer policies than per-selector (spend limits, target allowlists).
    /// @return True when `caller` may invoke the core function identified by `selector`
    ///         on behalf of `core`.
    function isAuthorized(address core, address caller, bytes4 selector, bytes calldata data)
        external
        view
        returns (bool);

    /// @notice Where the core's deposit fees go. Returning the authority itself lets the
    ///         authority accumulate and redistribute (role splits, stake-weighted
    ///         governance payouts); returning address(0) burns fees (value accrues to
    ///         all holders — the permissionless mode).
    function feeRecipient(address core) external view returns (address);
}

/// @notice Optional bootstrap hook: a core calls this from its constructor (and during
///         authority rotation) so a shared authority learns the core's initial
///         configuration. Keyed by msg.sender (the core). The payload is arbitrary data:
///         callers are already authenticated by the core, so each authority interprets it.
interface IAuthorityClaimable {
    function claim(bytes calldata data) external;
}
