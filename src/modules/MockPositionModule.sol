// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

/// @notice Per-asset, multi-core mock position: one underlying asset, a per-core
///         principal ledger, and a global pro-rata yield multiplier, so yield and loss
///         socialize across all participating cores in base-asset terms while each
///         core's claim stays isolated.
contract MockPositionModule is IPositionModule {
    using SafeERC20 for IERC20;

    error InvalidAddress();
    error InvalidAsset(IERC20 expected, IERC20 actual);
    error InsufficientPositionAssets(uint256 requested, uint256 available);
    error UnexpectedBalanceDelta(uint256 expected, uint256 actual);
    error LossExceedsPosition(uint256 loss, uint256 position);
    error Broken();

    uint256 private constant WAD = 1e18;

    IERC20 public immutable asset;
    uint256 public maxWithdraw = type(uint256).max;
    bool public broken;

    mapping(address core => uint256 principal) public principalOf;
    uint256 public totalPrincipal;
    /// @dev Pro-rata value multiplier, scaled by 1e18: totalAssets = principal * mult / WAD.
    uint256 public yieldMultiplier = WAD;

    constructor(IERC20 asset_) {
        if (address(asset_) == address(0)) revert InvalidAddress();
        asset = asset_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }

    /// @dev Total base-asset value attributable to all cores.
    function totalManaged() public view returns (uint256) {
        return totalPrincipal * yieldMultiplier / WAD;
    }

    function totalAssets(address core, IERC20 asset_) external view returns (uint256) {
        if (broken) revert Broken();
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
        return principalOf[core] * yieldMultiplier / WAD;
    }

    /// @dev Yield is minted as new underlying held by the module and socialized
    ///      pro-rata through the multiplier (no-op while nothing is deposited).
    function setYield(uint256 amount) external {
        uint256 principal = totalPrincipal;
        if (principal == 0) return;
        (bool ok,) = address(asset).call(abi.encodeWithSignature("mint(address,uint256)", address(this), amount));
        if (!ok) revert UnexpectedBalanceDelta(amount, 0);
        yieldMultiplier += amount * WAD / principal;
    }

    /// @dev Loss destroys underlying held by the module and socializes pro-rata.
    function setLoss(uint256 amount) external {
        uint256 managed = totalManaged();
        if (amount > managed) revert LossExceedsPosition(amount, managed);
        uint256 principal = totalPrincipal;
        yieldMultiplier -= amount * WAD / principal;
        asset.safeTransfer(address(0xdead), amount);
    }

    function setBroken(bool value) external {
        broken = value;
    }

    function setMaxWithdraw(uint256 amount) external {
        maxWithdraw = amount;
    }

    /// @dev The core transfers `assets` to this module before calling; msg.sender is the core.
    function deposit(IERC20 asset_, uint256 assets) external returns (uint256 positionAmount) {
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
        principalOf[msg.sender] += assets;
        totalPrincipal += assets;
        return assets;
    }

    function withdraw(IERC20 asset_, uint256 assets, address receiver) external returns (uint256 positionAmount) {
        if (broken) revert Broken();
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
        if (assets > maxWithdraw) revert InsufficientPositionAssets(assets, maxWithdraw);
        uint256 available = principalOf[msg.sender] * yieldMultiplier / WAD;
        if (assets > available) revert InsufficientPositionAssets(assets, available);
        // Burning principal worth `assets` at the current multiplier; rounding dust
        // always stays with the module, never against the core.
        uint256 principalBurned = assets * WAD / yieldMultiplier;
        principalOf[msg.sender] -= principalBurned;
        totalPrincipal -= principalBurned;
        uint256 receiverBefore = asset.balanceOf(receiver);
        asset.safeTransfer(receiver, assets);
        uint256 receiverAfter = asset.balanceOf(receiver);
        if (receiverAfter - receiverBefore != assets) {
            revert UnexpectedBalanceDelta(assets, receiverAfter - receiverBefore);
        }
        return principalBurned;
    }
}
