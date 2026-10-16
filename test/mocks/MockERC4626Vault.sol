// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "openzeppelin-contracts/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice EIP-4626 mock covering share fees, caps, liquidity limits, yield, loss,
///         and an asynchronous mode where withdraw burns shares without sending assets.
contract MockERC4626Vault is ERC4626 {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;

    uint256 public withdrawFeeBps;
    uint256 public depositCap = type(uint256).max;
    uint256 public liquidityLimit = type(uint256).max;
    bool public asyncMode;

    constructor(IERC20 asset_) ERC4626(asset_) ERC20("Mock Vault", "mvUSD") {}

    function setWithdrawFeeBps(uint256 bps) external {
        withdrawFeeBps = bps;
    }

    function setDepositCap(uint256 cap) external {
        depositCap = cap;
    }

    function setLiquidityLimit(uint256 limit) external {
        liquidityLimit = limit;
    }

    function setAsyncMode(bool enabled) external {
        asyncMode = enabled;
    }

    /// @dev Simulates yield by donating assets to the vault.
    function accrue(uint256 amount) external {
        MockMintable(asset()).mint(address(this), amount);
    }

    /// @dev Simulates loss by removing assets from the vault.
    function lose(uint256 amount) external {
        IERC20(asset()).safeTransfer(msg.sender, amount);
    }

    function maxDeposit(address) public view override returns (uint256) {
        uint256 managed = totalAssets();
        if (managed >= depositCap) return 0;
        return depositCap - managed;
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        uint256 base = super.maxWithdraw(owner);
        uint256 liquid = IERC20(asset()).balanceOf(address(this));
        if (liquid < base) base = liquid;
        return base < liquidityLimit ? base : liquidityLimit;
    }

    /// @dev Withdraw fee is charged in extra shares; the assets stay exact.
    function previewWithdraw(uint256 assets) public view override returns (uint256 shares) {
        shares = super.previewWithdraw(assets);
        shares += (shares * withdrawFeeBps) / BPS;
    }

    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        if (asyncMode) {
            // Asynchronous vault behavior: shares are burned now, assets arrive later.
            if (caller != owner) _spendAllowance(owner, caller, shares);
            _burn(owner, shares);
            emit Withdraw(caller, receiver, owner, 0, shares);
            return;
        }
        super._withdraw(caller, receiver, owner, assets, shares);
    }
}

interface MockMintable {
    function mint(address to, uint256 amount) external;
}
