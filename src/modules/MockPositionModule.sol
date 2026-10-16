// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

/// @notice Multi-tenant mock position: one underlying asset, independent per-core
///         balances, and per-core yield/loss controls for tests.
contract MockPositionModule is IPositionModule {
    using SafeERC20 for IERC20;

    error InvalidAddress();
    error InvalidAsset(IERC20 expected, IERC20 actual);
    error InsufficientPositionAssets(uint256 requested, uint256 available);
    error UnexpectedBalanceDelta(uint256 expected, uint256 actual);
    error LossExceedsPosition(uint256 loss, uint256 position);

    IERC20 public immutable asset;
    uint256 public maxWithdraw = type(uint256).max;
    mapping(address core => uint256) public positionBalance;
    mapping(address core => uint256) public yieldAmount;
    mapping(address core => uint256) public lossAmount;

    constructor(IERC20 asset_) {
        if (address(asset_) == address(0)) revert InvalidAddress();
        asset = asset_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }

    function totalAssets(address core, IERC20 asset_) external view returns (uint256) {
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
        uint256 position = positionBalance[core];
        uint256 total = position + yieldAmount[core];
        if (total < position) revert UnexpectedBalanceDelta(position, total);
        if (lossAmount[core] > total) revert LossExceedsPosition(lossAmount[core], total);
        return total - lossAmount[core];
    }

    function setYield(address core, uint256 amount) external {
        yieldAmount[core] = amount;
    }

    function setLoss(address core, uint256 amount) external {
        uint256 total = this.totalAssets(core, asset);
        if (amount > total) revert LossExceedsPosition(amount, total);
        lossAmount[core] = amount;
    }

    function setMaxWithdraw(uint256 amount) external {
        maxWithdraw = amount;
    }

    function deposit(IERC20 asset_, uint256 assets) external returns (uint256 positionAmount) {
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
        positionBalance[msg.sender] += assets;
        return assets;
    }

    function withdraw(IERC20 asset_, uint256 assets, address receiver) external returns (uint256 positionAmount) {
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
        if (assets > maxWithdraw) revert InsufficientPositionAssets(assets, maxWithdraw);
        uint256 balance = positionBalance[msg.sender];
        if (assets > balance) revert InsufficientPositionAssets(assets, balance);
        positionBalance[msg.sender] = balance - assets;
        uint256 receiverBefore = asset.balanceOf(receiver);
        asset.safeTransfer(receiver, assets);
        uint256 receiverAfter = asset.balanceOf(receiver);
        if (receiverAfter - receiverBefore != assets) {
            revert UnexpectedBalanceDelta(assets, receiverAfter - receiverBefore);
        }
        return assets;
    }
}
