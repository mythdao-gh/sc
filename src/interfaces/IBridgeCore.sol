// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

/// @notice The surface a bridge module needs from a modular token core: capability-scoped
///         mint and burn, nothing else. The bridge never asks who governs the core.
interface IBridgeCore {
    function moduleMint(address target, uint256 amount) external;
    function moduleBurn(address from, uint256 amount) external;
    function moduleBurnFrom(address from, uint256 amount) external;
}
