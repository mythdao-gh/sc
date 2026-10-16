// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

/// @notice Multi-tenant synchronous position adapter. One module can serve many cores
///         and many assets: the core identifies itself (msg.sender for state-changing
///         calls) and names the asset explicitly.
interface IPositionModule {
    /// @dev The single asset this module manages; the core verifies it on registration.
    function asset() external view returns (IERC20);

    /// @dev Realizable value of `core`'s position in `asset`, denominated in the asset.
    function totalAssets(address core, IERC20 asset) external view returns (uint256);

    /// @dev The core transfers `assets` of `asset` to the adapter before this call;
    ///      msg.sender is the core.
    function deposit(IERC20 asset, uint256 assets) external returns (uint256 positionAmount);

    /// @dev The adapter must transfer `assets` of `asset` to receiver during this call;
    ///      msg.sender is the core.
    function withdraw(IERC20 asset, uint256 assets, address receiver) external returns (uint256 positionAmount);
}
