// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "openzeppelin-contracts/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

/// @notice Per-asset, multi-core EIP-4626 position module: one instance vaults ONE asset
///         into ONE vault, shared by every core that registers it. All cores hold the
///         same vault share class, so yield accrues pro-rata and transparently: shares
///         are minted/burned under the hood while cores only ever see base-asset
///         amounts. The binding is immutable, so the module has no admin surface at all.
/// @dev Previews plan; only measured balance and share deltas authorize success.
///      Asynchronous vaults are unsupported: the core's balance-delta check reverts
///      any withdrawal whose assets do not arrive in the same transaction.
contract ERC4626PositionModule is IPositionModule {
    using SafeERC20 for IERC20;

    error InvalidAddress();
    error InvalidAsset(IERC20 expected, IERC20 actual);
    error VaultAssetMismatch(IERC20 asset, address vaultAsset);
    error AmountRequired();
    error DepositAboveLimit(uint256 assets, uint256 maxAssets);
    error WithdrawAboveLimit(uint256 assets, uint256 maxAssets);
    error ShareDeltaMismatch(uint256 expected, uint256 actual);

    IERC20 public immutable asset;
    IERC4626 public immutable vault;

    /// @dev Vault shares held on behalf of each core.
    mapping(address core => uint256 shares) public positions;

    constructor(IERC20 asset_, IERC4626 vault_) {
        if (address(asset_) == address(0) || address(vault_) == address(0)) revert InvalidAddress();
        if (vault_.asset() != address(asset_)) revert VaultAssetMismatch(asset_, vault_.asset());
        asset = asset_;
        vault = vault_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }

    function _checkAsset(IERC20 asset_) internal view {
        if (asset_ != asset) revert InvalidAsset(asset, asset_);
    }

    /// @dev Realizable value is what redeeming the core's shares would return now.
    ///      previewRedeem is tried first because it includes fees; convertToAssets is
    ///      the conservative fallback when previewRedeem cannot answer.
    function totalAssets(address core, IERC20 asset_) external view returns (uint256) {
        _checkAsset(asset_);
        uint256 shares = positions[core];
        if (shares == 0) return 0;
        try vault.previewRedeem(shares) returns (uint256 assets) {
            return assets;
        } catch {
            return vault.convertToAssets(shares);
        }
    }

    /// @dev The core transfers `assets` to this module before calling; msg.sender is the core.
    function deposit(IERC20 asset_, uint256 assets) external returns (uint256 shares) {
        _checkAsset(asset_);
        if (assets == 0) revert AmountRequired();
        uint256 maxAssets = vault.maxDeposit(address(this));
        if (assets > maxAssets) revert DepositAboveLimit(assets, maxAssets);

        uint256 sharesBefore = vault.balanceOf(address(this));
        asset.forceApprove(address(vault), assets);
        shares = vault.deposit(assets, address(this));
        asset.forceApprove(address(vault), 0);

        uint256 minted = vault.balanceOf(address(this)) - sharesBefore;
        if (minted != shares) revert ShareDeltaMismatch(shares, minted);
        positions[msg.sender] += shares;
    }

    /// @dev Assets must reach `receiver` during this call; the core verifies the delta.
    ///      Burning more shares than the core holds reverts, so tenants can never touch
    ///      each other's value even though the vault pool is shared.
    function withdraw(IERC20 asset_, uint256 assets, address receiver) external returns (uint256 shares) {
        _checkAsset(asset_);
        if (assets == 0) revert AmountRequired();
        uint256 maxAssets = vault.maxWithdraw(address(this));
        if (assets > maxAssets) revert WithdrawAboveLimit(assets, maxAssets);

        uint256 sharesBefore = vault.balanceOf(address(this));
        shares = vault.withdraw(assets, receiver, address(this));
        uint256 burned = sharesBefore - vault.balanceOf(address(this));
        if (burned != shares) revert ShareDeltaMismatch(shares, burned);
        positions[msg.sender] -= shares;
    }
}
