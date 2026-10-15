// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "openzeppelin-contracts/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

/// @notice Synchronous position adapter binding one EIP-4626 vault.
/// @dev Previews plan; only measured balance and share deltas authorize success.
///      Asynchronous vaults are unsupported: the core's balance-delta check reverts
///      any withdrawal whose assets do not arrive in the same transaction.
contract ERC4626PositionModule is IPositionModule {
    using SafeERC20 for IERC20;

    error InvalidVault();
    error VaultAssetMismatch(address expected, address actual);
    error AmountRequired();
    error DepositAboveLimit(uint256 assets, uint256 maxAssets);
    error WithdrawAboveLimit(uint256 assets, uint256 maxAssets);
    error ShareDeltaMismatch(uint256 expected, uint256 actual);

    IERC4626 public immutable vault;

    constructor(IERC4626 vault_) {
        if (address(vault_) == address(0)) revert InvalidVault();
        if (vault_.asset() == address(0)) revert VaultAssetMismatch(address(0), vault_.asset());
        vault = vault_;
    }

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }

    function asset() external view returns (IERC20) {
        return IERC20(vault.asset());
    }

    /// @dev Realizable value is what redeeming the held shares would return now.
    ///      previewRedeem is tried first because it includes fees; convertToAssets is
    ///      the conservative fallback when previewRedeem cannot answer.
    function totalAssets() external view returns (uint256) {
        uint256 shares = vault.balanceOf(address(this));
        if (shares == 0) return 0;
        try vault.previewRedeem(shares) returns (uint256 assets) {
            return assets;
        } catch {
            return vault.convertToAssets(shares);
        }
    }

    /// @dev The core transfers `assets` to this adapter before calling.
    function deposit(uint256 assets) external returns (uint256 shares) {
        if (assets == 0) revert AmountRequired();
        uint256 maxAssets = vault.maxDeposit(address(this));
        if (assets > maxAssets) revert DepositAboveLimit(assets, maxAssets);

        uint256 sharesBefore = vault.balanceOf(address(this));
        IERC20(vault.asset()).forceApprove(address(vault), assets);
        shares = vault.deposit(assets, address(this));
        IERC20(vault.asset()).forceApprove(address(vault), 0);

        uint256 minted = vault.balanceOf(address(this)) - sharesBefore;
        if (minted != shares) revert ShareDeltaMismatch(shares, minted);
    }

    /// @dev Assets must reach `receiver` during this call; the core verifies the delta.
    function withdraw(uint256 assets, address receiver) external returns (uint256 shares) {
        if (assets == 0) revert AmountRequired();
        uint256 maxAssets = vault.maxWithdraw(address(this));
        if (assets > maxAssets) revert WithdrawAboveLimit(assets, maxAssets);

        uint256 sharesBefore = vault.balanceOf(address(this));
        shares = vault.withdraw(assets, receiver, address(this));
        uint256 burned = sharesBefore - vault.balanceOf(address(this));
        if (burned != shares) revert ShareDeltaMismatch(shares, burned);
    }
}
