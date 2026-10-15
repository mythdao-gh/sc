// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

contract MockPositionModule is IPositionModule {
    using SafeERC20 for IERC20;

    error InvalidAddress();
    error InvalidAsset(IERC20 expected, IERC20 actual);
    error InsufficientPositionAssets(uint256 requested, uint256 available);
    error UnexpectedBalanceDelta(uint256 expected, uint256 actual);
    error LossExceedsPosition(uint256 loss, uint256 position);

    IERC20 public immutable asset;
    uint256 public yieldAmount;
    uint256 public lossAmount;
    uint256 public maxWithdraw = type(uint256).max;

    constructor(IERC20 asset_) {
        if (address(asset_) == address(0)) revert InvalidAddress();
        asset = asset_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }

    function totalAssets() external view returns (uint256) {
        uint256 position = asset.balanceOf(address(this));
        uint256 total = position + yieldAmount;
        if (total < position) revert UnexpectedBalanceDelta(position, total);
        if (lossAmount > total) revert LossExceedsPosition(lossAmount, total);
        return total - lossAmount;
    }

    function setYield(uint256 amount) external {
        yieldAmount = amount;
    }

    function setLoss(uint256 amount) external {
        uint256 total = this.totalAssets();
        if (amount > total) revert LossExceedsPosition(amount, total);
        lossAmount = amount;
    }

    function setMaxWithdraw(uint256 amount) external {
        maxWithdraw = amount;
    }

    function deposit(uint256 assets) external returns (uint256 positionAmount) {
        positionAmount = assets;
    }

    function withdraw(uint256 assets, address receiver) external returns (uint256 positionAmount) {
        if (assets > maxWithdraw) revert InsufficientPositionAssets(assets, maxWithdraw);
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (assets > beforeBalance) revert InsufficientPositionAssets(assets, beforeBalance);
        uint256 receiverBefore = asset.balanceOf(receiver);
        asset.safeTransfer(receiver, assets);
        uint256 receiverAfter = asset.balanceOf(receiver);
        if (receiverAfter - receiverBefore != assets) {
            revert UnexpectedBalanceDelta(assets, receiverAfter - receiverBefore);
        }
        return assets;
    }
}
