// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {IAuthorityModule, IAuthorityClaimable} from "../interfaces/IAuthorityModule.sol";
import {IBridgeCore} from "../interfaces/IBridgeCore.sol";
import {IModule, ModuleCapabilities} from "../interfaces/IModule.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";

/// @notice Minimal modular token core. Administrative authorization is delegated to a
///         pluggable authority module (EOA/multisig, governance, or a null module for
///         permissionless mode); operational powers live in capability-scoped modules.
contract ModularTokenCore is ERC20, ReentrancyGuard, IBridgeCore {
    using SafeERC20 for IERC20;

    event ModuleRegistered(address indexed module, uint256 capabilities);
    event PositionModuleRegistered(IERC20 indexed asset, IPositionModule indexed module);
    event AuthorityUpdated(IAuthorityModule indexed previous, IAuthorityModule indexed next);
    event FeeRecipientUpdated(address indexed previous, address indexed next);
    event ModuleSetFinalized();

    error InvalidAddress();
    error InvalidAuthority();
    error AuthorityUnauthorized(address caller);
    error ModuleSetAlreadyFinalized();
    error ModuleSetFrozen();
    error PositionModuleUnhealthy(IERC20 asset, IPositionModule module);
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

    IAuthorityModule public authority;
    address public feeRecipient;
    bool public moduleSetFinalized;

    mapping(address module => uint256 capabilities) public moduleCapabilities;
    mapping(IERC20 asset => uint256 bits) public margin;

    struct PositionRegistration {
        IERC20 asset;
        IPositionModule module;
    }

    mapping(IERC20 asset => IPositionModule module) public positionModule;
    PositionRegistration[] public positionModules;
    uint256 public moduleMintOutstanding;

    constructor(IAuthorityModule authority_, address initialHolder, string memory name, string memory symbol)
        ERC20(name, symbol)
    {
        if (address(authority_).code.length == 0) revert InvalidAuthority();
        if (initialHolder == address(0)) revert InvalidAddress();
        authority = authority_;
        feeRecipient = initialHolder;
        // Multi-tenant authorities (e.g. OwnedAuthority) learn their per-core owner here.
        // The claim is keyed by msg.sender, so it is safe even before our code exists;
        // authorities without a claim hook simply ignore the call.
        try IAuthorityClaimable(address(authority_)).claim(abi.encode(initialHolder)) {} catch {}
        _mint(initialHolder, 1_000_000_000_000_000_000);
    }

    modifier onlyAuthority() {
        _checkAuthority();
        _;
    }

    function _checkAuthority() internal view {
        if (!authority.isAuthorized(address(this), msg.sender, msg.sig)) revert AuthorityUnauthorized(msg.sender);
    }

    function positionModuleCount() external view returns (uint256) {
        return positionModules.length;
    }

    /// @param data arbitrary bootstrap payload for the new authority module, claimed
    ///        atomically so the core can never be stranded on an unconfigured authority.
    ///        OwnedAuthority expects abi.encode(owner); NullAuthority ignores it.
    function setAuthority(IAuthorityModule next, bytes calldata data) external onlyAuthority {
        if (address(next).code.length == 0) revert InvalidAuthority();
        emit AuthorityUpdated(authority, next);
        authority = next;
        try IAuthorityClaimable(address(next)).claim(data) {} catch {}
    }

    function setFeeRecipient(address next) external onlyAuthority {
        if (next == address(0)) revert InvalidAddress();
        emit FeeRecipientUpdated(feeRecipient, next);
        feeRecipient = next;
    }

    /// @notice One-way freeze of the module set. Every registered position module must
    ///         answer a health check first, so a broken module cannot be locked in.
    function finalizeModuleSet() external onlyAuthority {
        if (moduleSetFinalized) revert ModuleSetAlreadyFinalized();
        for (uint256 i = 0; i < positionModules.length; ++i) {
            PositionRegistration storage registration = positionModules[i];
            try registration.module.totalAssets(address(this), registration.asset) returns (uint256) {}
            catch {
                revert PositionModuleUnhealthy(registration.asset, registration.module);
            }
        }
        moduleSetFinalized = true;
        emit ModuleSetFinalized();
    }

    function registerModule(address module, uint256 capabilities) external onlyAuthority {
        if (moduleSetFinalized) revert ModuleSetFrozen();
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

    /// @dev Multi-tenant modules declare no per-asset binding; the core keeps the
    ///      asset mapping and the module validates its own vault configuration.
    function registerPositionModule(IERC20 asset, IPositionModule module) external onlyAuthority {
        if (moduleSetFinalized) revert ModuleSetFrozen();
        if (address(module) == address(0)) revert InvalidAddress();
        if (moduleCapabilities[address(module)] == 0) {
            _registerModule(address(module), ModuleCapabilities.POSITION_MANAGER);
        } else {
            _requireModule(address(module), ModuleCapabilities.POSITION_MANAGER);
        }
        if (address(positionModule[asset]) != address(0)) revert PositionModuleExists(asset);
        positionModule[asset] = module;
        positionModules.push(PositionRegistration({asset: asset, module: module}));
        emit PositionModuleRegistered(asset, module);
    }

    function addMargin(IERC20 asset, uint256 amount) external onlyAuthority {
        margin[asset] += amount;
    }

    function subMargin(IERC20 asset, uint256 amount) external onlyAuthority {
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
            assets += position.totalAssets(address(this), asset);
            if (assets < asset.balanceOf(address(this))) revert ManagedAssetOverflow(asset);
        }
    }

    /// @dev Callable by the authority (rebalancing) or by the position module itself.
    function allocate(IERC20 asset, uint256 assets) external nonReentrant returns (uint256 positionAmount) {
        address positionAddress = address(positionModule[asset]);
        if (positionAddress == address(0)) {
            revert ModuleCapabilityMissing(msg.sender, ModuleCapabilities.POSITION_MANAGER);
        }
        if (msg.sender != positionAddress) _checkAuthority();
        if (assets == 0) revert DepositAmountRequired();
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (assets > beforeBalance) revert InsufficientManagedAssets(asset, assets, beforeBalance);
        uint256 beforePosition = IPositionModule(positionAddress).totalAssets(address(this), asset);
        asset.safeTransfer(positionAddress, assets);
        positionAmount = IPositionModule(positionAddress).deposit(asset, assets);
        uint256 afterBalance = asset.balanceOf(address(this));
        uint256 afterPosition = IPositionModule(positionAddress).totalAssets(address(this), asset);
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

        _mint(feeRecipient, fee);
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
            position.withdraw(asset, shortfall, address(this));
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

    function moduleMint(address target, uint256 amount) external override {
        _requireModule(msg.sender, ModuleCapabilities.MINT_BURN);
        uint256 outstanding = moduleMintOutstanding + amount;
        if (outstanding > MODULE_MINT_CAP) {
            revert ModuleCapabilityMismatch(msg.sender, MODULE_MINT_CAP, outstanding);
        }
        moduleMintOutstanding = outstanding;
        _mint(target, amount);
    }

    function moduleBurn(address from, uint256 amount) external override {
        _requireModule(msg.sender, ModuleCapabilities.MINT_BURN);
        _burn(from, amount);
        _releaseModuleMintCapacity(amount);
    }

    function moduleBurnFrom(address from, uint256 amount) external override {
        _requireModule(msg.sender, ModuleCapabilities.MINT_BURN);
        _spendAllowance(from, msg.sender, amount);
        _burn(from, amount);
        _releaseModuleMintCapacity(amount);
    }

    /// @dev The cap tracks net outstanding module mints, so a burn/mint bridge can relay
    ///      unlimited cumulative volume while its live liability stays bounded. Burns of
    ///      originally-issued supply floor the counter at zero.
    function _releaseModuleMintCapacity(uint256 amount) internal {
        uint256 outstanding = moduleMintOutstanding;
        moduleMintOutstanding = outstanding > amount ? outstanding - amount : 0;
    }
}
