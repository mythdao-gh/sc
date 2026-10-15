// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

/// @notice Synchronous position adapter for one underlying ERC-20 asset.
interface IPositionModule {
    function asset() external view returns (IERC20);

    function totalAssets() external view returns (uint256);

    /// @dev The core transfers assets to the adapter before this call.
    function deposit(uint256 assets) external returns (uint256 positionAmount);

    /// @dev The adapter must transfer assets to receiver during this call.
    function withdraw(uint256 assets, address receiver) external returns (uint256 positionAmount);
}
