// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "openzeppelin-contracts/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {IAuthorityModule} from "../interfaces/IAuthorityModule.sol";
import {ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

interface ICoreAuthorityView {
    function authority() external view returns (IAuthorityModule);
}

/// @notice Multi-tenant EIP-4626 position module: one deployment can vault reserves for
///         many cores and many assets at once. Each (core, asset) pair binds to one vault;
///         the binding is set by that core's authority. Shares are pooled in the module
///         but accounted per (core, asset), so tenants can never touch each other's value.
/// @dev Previews plan; only measured balance and share deltas authorize success.
///      Asynchronous vaults are unsupported: the core's balance-delta check reverts
///      any withdrawal whose assets do not arrive in the same transaction.
contract ERC4626PositionModule is IPositionModule {
    using SafeERC20 for IERC20;

    struct Position {
        IERC4626 vault;
        uint256 shares;
    }

    error InvalidAddress();
    error NotAuthorized(address core, address caller);
    error VaultAssetMismatch(address core, IERC20 asset, address vaultAsset);
    error VaultAlreadyBound(address core, IERC20 asset);
    error NoVaultBound(address core, IERC20 asset);
    error AmountRequired();
    error DepositAboveLimit(uint256 assets, uint256 maxAssets);
    error WithdrawAboveLimit(uint256 assets, uint256 maxAssets);
    error ShareDeltaMismatch(uint256 expected, uint256 actual);

    mapping(address core => mapping(IERC20 asset => Position)) public positions;

    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }

    /// @notice Bind (core, asset) to a vault. Authorized by that core's authority module,
    ///         so multisig and governance modes apply; permissionless cores cannot rebind.
    function setVault(address core, IERC20 asset, IERC4626 vault) external {
        if (core == address(0) || address(vault) == address(0)) revert InvalidAddress();
        IAuthorityModule authority = ICoreAuthorityView(core).authority();
        if (!authority.isAuthorized(core, msg.sender, msg.sig, msg.data)) revert NotAuthorized(core, msg.sender);
        if (vault.asset() != address(asset)) revert VaultAssetMismatch(core, asset, vault.asset());
        Position storage position = positions[core][asset];
        if (address(position.vault) != address(0)) revert VaultAlreadyBound(core, asset);
        position.vault = vault;
    }

    function _position(address core, IERC20 asset) internal view returns (Position storage position) {
        position = positions[core][asset];
        if (address(position.vault) == address(0)) revert NoVaultBound(core, asset);
    }

    /// @dev Realizable value is what redeeming the core's shares would return now.
    ///      previewRedeem is tried first because it includes fees; convertToAssets is
    ///      the conservative fallback when previewRedeem cannot answer.
    function totalAssets(address core, IERC20 asset) external view returns (uint256) {
        Position storage position = positions[core][asset];
        if (address(position.vault) == address(0) || position.shares == 0) return 0;
        try position.vault.previewRedeem(position.shares) returns (uint256 assets) {
            return assets;
        } catch {
            return position.vault.convertToAssets(position.shares);
        }
    }

    /// @dev The core transfers `assets` to this module before calling; msg.sender is the core.
    function deposit(IERC20 asset, uint256 assets) external returns (uint256 shares) {
        if (assets == 0) revert AmountRequired();
        Position storage position = _position(msg.sender, asset);
        uint256 maxAssets = position.vault.maxDeposit(address(this));
        if (assets > maxAssets) revert DepositAboveLimit(assets, maxAssets);

        uint256 sharesBefore = position.vault.balanceOf(address(this));
        IERC20(position.vault.asset()).forceApprove(address(position.vault), assets);
        shares = position.vault.deposit(assets, address(this));
        IERC20(position.vault.asset()).forceApprove(address(position.vault), 0);

        uint256 minted = position.vault.balanceOf(address(this)) - sharesBefore;
        if (minted != shares) revert ShareDeltaMismatch(shares, minted);
        position.shares += shares;
    }

    /// @dev Assets must reach `receiver` during this call; the core verifies the delta.
    function withdraw(IERC20 asset, uint256 assets, address receiver) external returns (uint256 shares) {
        if (assets == 0) revert AmountRequired();
        Position storage position = _position(msg.sender, asset);
        uint256 maxAssets = position.vault.maxWithdraw(address(this));
        if (assets > maxAssets) revert WithdrawAboveLimit(assets, maxAssets);

        uint256 sharesBefore = position.vault.balanceOf(address(this));
        shares = position.vault.withdraw(assets, receiver, address(this));
        uint256 burned = sharesBefore - position.vault.balanceOf(address(this));
        if (burned != shares) revert ShareDeltaMismatch(shares, burned);
        position.shares -= shares;
    }
}
