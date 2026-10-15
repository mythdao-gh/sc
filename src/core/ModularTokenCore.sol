// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {IModule, ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

contract ModularTokenCore is ERC20, Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    event ModuleRegistered(address indexed module, uint256 capabilities);
    event PositionModuleRegistered(IERC20 indexed asset, IPositionModule indexed module);

    error InvalidAddress();
    error ModuleAlreadyRegistered(address module);
    error ModuleNotRegistered(address module);
    error ModuleCapabilityMissing(address module, uint256 capability);
    error ModuleCapabilityMismatch(address module, uint256 expected, uint256 actual);
    error PositionModuleExists(IERC20 asset);
    error PositionModuleAssetMismatch(IPositionModule module, address expected, address actual);
    error MarginRequired(IERC20 asset);
    error MarginTooLarge(IERC20 asset);
    error DepositAmountRequired();
    error FeeRoundsToZero(IERC20 asset);
    error WithdrawalAmountRequired();
    error ManagedAssetOverflow(IERC20 asset);
    error WithdrawalTooLarge(uint256 amount, uint256 supply);
    error WithdrawalValueZero();
    error InsufficientManagedAssets(IERC20 asset, uint256 required, uint256 available);
    error UnexpectedBalanceDelta(IERC20 asset, uint256 expected, uint256 actual);
    error UnexpectedAllowanceDelta(IERC20 asset, uint256 expected, uint256 actual);

    uint256 public constant MAX_MARGIN = 64;
    uint256 public constant MODULE_MINT_CAP = 1_000_000_000_000_000_000;

    mapping(address module => uint256 capabilities) public moduleCapabilities;
    mapping(IERC20 asset => uint256 bits) public margin;
    mapping(IERC20 asset => IPositionModule module) public positionModule;
    uint256 public moduleMinted;

    constructor(address owner, string memory name, string memory symbol) ERC20(name, symbol) Ownable(owner) {
        if (owner == address(0)) revert InvalidAddress();
        _mint(owner, 1_000_000_000_000_000_000);
    }

    function registerModule(address module, uint256 capabilities) external onlyOwner {
        _registerModule(module, capabilities);
    }

    function _registerModule(address module, uint256 capabilities) internal {
        if (module == address(0)) revert InvalidAddress();
        if (capabilities == 0) revert ModuleCapabilityMismatch(module, capabilities, 0);
        if (moduleCapabilities[module] != 0) revert ModuleAlreadyRegistered(module);
        uint256 declared = IModule(module).moduleCapabilities();
        if (declared != capabilities) revert ModuleCapabilityMismatch(module, capabilities, declared);
        moduleCapabilities[module] = capabilities;
        emit ModuleRegistered(module, capabilities);
    }

    function _requireModule(address module, uint256 capability) internal view {
        uint256 capabilities = moduleCapabilities[module];
        if (capabilities == 0) revert ModuleNotRegistered(module);
        if (capabilities & capability == 0) revert ModuleCapabilityMissing(module, capability);
    }

    function registerPositionModule(IERC20 asset, IPositionModule module) external onlyOwner {
        if (address(module) == address(0)) revert InvalidAddress();
        if (address(module.asset()) != address(asset)) {
            revert PositionModuleAssetMismatch(module, address(asset), address(module.asset()));
        }
        if (moduleCapabilities[address(module)] == 0) {
            _registerModule(address(module), ModuleCapabilities.POSITION_MANAGER);
        } else {
            _requireModule(address(module), ModuleCapabilities.POSITION_MANAGER);
        }
        if (address(positionModule[asset]) != address(0)) revert PositionModuleExists(asset);
        positionModule[asset] = module;
        emit PositionModuleRegistered(asset, module);
    }

    function addMargin(IERC20 asset, uint256 amount) external onlyOwner {
        margin[asset] += amount;
    }

    function subMargin(IERC20 asset, uint256 amount) external onlyOwner {
        if (amount > margin[asset]) {
            margin[asset] = 0;
        } else {
            margin[asset] -= amount;
        }
    }

    function managedAssets(IERC20 asset) public view returns (uint256 assets) {
        assets = asset.balanceOf(address(this));
        IPositionModule position = positionModule[asset];
        if (address(position) != address(0)) {
            assets += position.totalAssets();
            if (assets < asset.balanceOf(address(this))) revert ManagedAssetOverflow(asset);
        }
    }

    function allocate(IERC20 asset, uint256 assets) external nonReentrant returns (uint256 positionAmount) {
        address positionAddress = address(positionModule[asset]);
        if (msg.sender != owner() && msg.sender != positionAddress) {
            revert ModuleCapabilityMissing(msg.sender, ModuleCapabilities.POSITION_MANAGER);
        }
        if (positionAddress == address(0)) {
            revert ModuleCapabilityMissing(msg.sender, ModuleCapabilities.POSITION_MANAGER);
        }
        if (assets == 0) revert DepositAmountRequired();
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (assets > beforeBalance) revert InsufficientManagedAssets(asset, assets, beforeBalance);
        uint256 beforePosition = IPositionModule(positionAddress).totalAssets();
        asset.safeTransfer(positionAddress, assets);
        positionAmount = IPositionModule(positionAddress).deposit(assets);
        uint256 afterBalance = asset.balanceOf(address(this));
        uint256 afterPosition = IPositionModule(positionAddress).totalAssets();
        if (beforeBalance - afterBalance != assets) {
            revert UnexpectedBalanceDelta(asset, assets, beforeBalance - afterBalance);
        }
        if (afterPosition < beforePosition) revert UnexpectedBalanceDelta(asset, beforePosition, afterPosition);
    }

    function _mintForDeposit(IERC20 asset, uint256 amount, address target, address src)
        internal
        returns (uint256 minted)
    {
        if (amount == 0) revert DepositAmountRequired();
        uint256 managed = managedAssets(asset);
        uint256 feeBits = margin[asset];
        if (feeBits == 0) revert MarginRequired(asset);
        if (feeBits > MAX_MARGIN) revert MarginTooLarge(asset);

        uint256 supply = totalSupply();
        uint256 gross = (amount * supply) / managed;
        uint256 fee = gross >> feeBits;
        if (fee == 0) revert FeeRoundsToZero(asset);
        minted = gross - fee;

        uint256 beforeBalance = asset.balanceOf(address(this));
        asset.safeTransferFrom(src, address(this), amount);
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received != amount) revert UnexpectedBalanceDelta(asset, amount, received);

        _mint(owner(), fee);
        _mint(target, minted);
    }

    function deposit(IERC20 asset, uint256 amount, address target, address src)
        external
        nonReentrant
        returns (uint256)
    {
        return _mintForDeposit(asset, amount, target, src);
    }

    function _withdrawAssets(IERC20 asset, uint256 amount, address target) internal returns (uint256 expected) {
        if (amount == 0) revert WithdrawalAmountRequired();
        uint256 supply = totalSupply();
        if (amount > supply) revert WithdrawalTooLarge(amount, supply);
        expected = (amount * managedAssets(asset)) / supply;
        if (expected == 0) revert WithdrawalValueZero();

        uint256 idleBefore = asset.balanceOf(address(this));
        if (idleBefore < expected) {
            IPositionModule position = positionModule[asset];
            if (address(position) == address(0)) {
                revert InsufficientManagedAssets(asset, expected, idleBefore);
            }
            uint256 shortfall = expected - idleBefore;
            uint256 beforeBalance = asset.balanceOf(address(this));
            position.withdraw(shortfall, address(this));
            uint256 received = asset.balanceOf(address(this)) - beforeBalance;
            if (received != shortfall) revert UnexpectedBalanceDelta(asset, shortfall, received);
        }

        _burn(msg.sender, amount);

        uint256 targetBefore = asset.balanceOf(target);
        asset.safeTransfer(target, expected);
        uint256 targetDelta = asset.balanceOf(target) - targetBefore;
        if (targetDelta != expected) revert UnexpectedBalanceDelta(asset, expected, targetDelta);
    }

    function withdraw(IERC20 asset, uint256 amount, address target) external nonReentrant returns (uint256) {
        return _withdrawAssets(asset, amount, target);
    }

    function withdrawApprove(IERC20 asset, uint256 amount, address target)
        external
        nonReentrant
        returns (uint256 expected)
    {
        if (amount == 0) revert WithdrawalAmountRequired();
        uint256 supply = totalSupply();
        if (amount > supply) revert WithdrawalTooLarge(amount, supply);
        expected = (amount * managedAssets(asset)) / supply;
        if (expected == 0) revert WithdrawalValueZero();

        _burn(msg.sender, amount);

        uint256 beforeAllowance = asset.allowance(address(this), target);
        asset.forceApprove(target, beforeAllowance + expected);
        uint256 afterAllowance = asset.allowance(address(this), target);
        if (afterAllowance - beforeAllowance != expected) {
            revert UnexpectedAllowanceDelta(asset, expected, afterAllowance - beforeAllowance);
        }
    }

    function moduleMint(address target, uint256 amount) external {
        _requireModule(msg.sender, ModuleCapabilities.MINT_BURN);
        if (moduleMinted + amount > MODULE_MINT_CAP) {
            revert ModuleCapabilityMismatch(msg.sender, MODULE_MINT_CAP, moduleMinted + amount);
        }
        moduleMinted += amount;
        _mint(target, amount);
    }

    function moduleBurn(address from, uint256 amount) external {
        _requireModule(msg.sender, ModuleCapabilities.MINT_BURN);
        _burn(from, amount);
    }

    function moduleBurnFrom(address from, uint256 amount) external {
        _requireModule(msg.sender, ModuleCapabilities.MINT_BURN);
        _spendAllowance(from, msg.sender, amount);
        _burn(from, amount);
    }
}
