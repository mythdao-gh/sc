// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {ERC20Upgradeable} from "openzeppelin-contracts-upgradeable/contracts/token/ERC20/ERC20Upgradeable.sol";
import {Initializable} from "openzeppelin-contracts-upgradeable/contracts/proxy/utils/Initializable.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {IAuthorityModule, IAuthorityClaimable} from "../interfaces/IAuthorityModule.sol";
import {IBridgeCore} from "../interfaces/IBridgeCore.sol";
import {IModule, ModuleCapabilities} from "../interfaces/IModule.sol";
import {Context} from "openzeppelin-contracts/contracts/utils/Context.sol";
import {ERC2771ContextUpgradeable} from "openzeppelin-contracts-upgradeable/contracts/metatx/ERC2771ContextUpgradeable.sol";
import {IPositionModule} from "../interfaces/IPositionModule.sol";
import {PrimedForwarder} from "../utils/PrimedForwarder.sol";
import {IWETH} from "../interfaces/IWETH.sol";

/// @notice Minimal modular token core. Administrative authorization is delegated to a
///         pluggable authority module (EOA/multisig, governance, or a null module for
///         permissionless mode); operational powers live in capability-scoped modules.
contract ModularTokenCore is ERC20Upgradeable, ReentrancyGuard, ERC2771ContextUpgradeable, IBridgeCore, Initializable {
    using SafeERC20 for IERC20;

    event ModuleRegistered(address indexed module, uint256 capabilities);
    event PositionModuleRegistered(IERC20 indexed asset, IPositionModule indexed module);
    event AuthorityUpdated(IAuthorityModule indexed previous, IAuthorityModule indexed next);
    event ModuleSetFinalized();
    event WethSet(address indexed weth);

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
    error WethNotConfigured();
    error EthSendFailed();
    error WethAlreadySet();
    error UnexpectedCall();

    uint256 public constant MAX_MARGIN = 64;
    uint256 public constant MODULE_MINT_CAP = 1_000_000_000_000_000_000;

    address _forwarder;

    IAuthorityModule public authority;
    bool public moduleSetFinalized;
    /// @notice Wrapped-native asset used for transparent ETH deposits/withdrawals.
    address public weth;

    mapping(address module => uint256 capabilities) public moduleCapabilities;
    mapping(IERC20 asset => uint256 bits) public margin;

    struct PositionRegistration {
        IERC20 asset;
        IPositionModule module;
    }

    mapping(IERC20 asset => IPositionModule module) public positionModule;
    PositionRegistration[] public positionModules;
    uint256 public moduleMintOutstanding;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() ERC2771ContextUpgradeable(address(0)){
        _disableInitializers();
    }

    /// @param forwarder The PrimedForwarder proxy fronting this core (address(0) for
    ///        direct deployments). When set, calls arriving through the proxy carry the
    ///        original sender as a calldata suffix (ERC-2771).
    /// @param config_ abi.encode(authority, authorityData, initialHolder, name, symbol,
    ///        weth) — primed through the proxy. authorityData is an arbitrary bootstrap
    ///        payload forwarded to the authority's claim hook, so a deployment can start
    ///        on a more advanced authority (OwnedAuthority expects abi.encode(owner);
    ///        NullAuthority ignores it).
    function initialize(address forwarder, bytes memory config_)
        external initializer
    {
        __ERC20_init(_nameOf(config_), _symbolOf(config_));
        _forwarder = forwarder;
        (IAuthorityModule authority_, bytes memory authorityData, address initialHolder,,, address weth_) =
            abi.decode(config_, (IAuthorityModule, bytes, address, string, string, address));
        if (address(authority_).code.length == 0) revert InvalidAuthority();
        if (initialHolder == address(0)) revert InvalidAddress();
        authority = authority_;
        weth = weth_;
        // Multi-tenant authorities (e.g. OwnedAuthority) learn their per-core owner here.
        // The claim is keyed by msg.sender; when fronted by a proxy it is routed through
        // the proxy so the authority keys the USER-FACING proxy address, matching the
        // checks in _checkAuthority. Authorities without a claim hook ignore the call.
        _claimAuthority(authority_, authorityData);
        _mint(initialHolder, 1_000_000_000_000_000_000);
    }
    function trustedForwarder() public view override returns (address) {
        return _forwarder;
    }

    function _nameOf(bytes memory config_) internal pure returns (string memory name_) {
        (,,, name_,,) = abi.decode(config_, (IAuthorityModule, bytes, address, string, string, address));
    }

    function _symbolOf(bytes memory config_) internal pure returns (string memory symbol_) {
        (,,,, symbol_,) = abi.decode(config_, (IAuthorityModule, bytes, address, string, string, address));
    }

    function _msgSender() internal view override(Context, ERC2771Context) returns (address) {
        return ERC2771Context._msgSender();
    }

    function _msgData() internal view override(Context, ERC2771Context) returns (bytes calldata) {
        return ERC2771Context._msgData();
    }

    function _contextSuffixLength() internal view override(Context, ERC2771Context) returns (uint256) {
        return ERC2771Context._contextSuffixLength();
    }

    modifier onlyAuthority() {
        _checkAuthority();
        _;
    }

    /// @dev The authority keys cores by their user-facing address: the proxy when
    ///      fronted, the core itself for direct deployments.
    function _authorityKey() internal view returns (address) {
        address forwarder = trustedForwarder();
        return forwarder == address(0) ? address(this) : forwarder;
    }

    function _checkAuthority() internal view {
        address caller = _msgSender();
        if (!authority.isAuthorized(_authorityKey(), caller, msg.sig, _msgData())) {
            revert AuthorityUnauthorized(caller);
        }
    }

    /// @dev Claims are keyed by msg.sender: through the proxy (so the authority keys the
    ///      user-facing address) when fronted, directly otherwise.
    function _claimAuthority(IAuthorityModule authority_, bytes memory data) internal {
        address forwarder = trustedForwarder();
        if (forwarder == address(0)) {
            try IAuthorityClaimable(address(authority_)).claim(data) {} catch {}
        } else {
            // Authorities without a claim hook (e.g. NullAuthority) ignore the call.
            try PrimedForwarder(payable(forwarder))
                .forwardCall(address(authority_), abi.encodeCall(IAuthorityClaimable.claim, (data))) {}
                catch {}
        }
    }

    /// @dev Fees go wherever the authority directs: a defined recipient, the authority
    ///      itself (role splits / stake-weighted payouts), or nowhere — a zero recipient
    ///      burns the fee, so value accrues to every holder (permissionless mode).
    function _mintFee(uint256 fee) internal {
        if (fee == 0) return;
        address recipient = authority.feeRecipient(address(this));
        if (recipient != address(0)) _mint(recipient, fee);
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
        _claimAuthority(next, data);
    }

    /// @notice Enable ETH wrapping by pointing at the chain's WETH. One-way: the default
    ///         deployment is byte-identical on every chain (no WETH primed); the
    ///         authority opts in later, or the deploy script primes it when
    ///         DIFFERENT_PER_CHAIN=1.
    function setWeth(address weth_) external onlyAuthority {
        if (weth != address(0)) revert WethAlreadySet();
        if (weth_ == address(0)) revert WethNotConfigured();
        weth = weth_;
        emit WethSet(weth_);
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

    /// @dev Position modules are per-asset; the core pins each asset to the module
    ///      whose declared asset matches.
    function registerPositionModule(IERC20 asset, IPositionModule module) external onlyAuthority {
        if (moduleSetFinalized) revert ModuleSetFrozen();
        if (address(module) == address(0)) revert InvalidAddress();
        IERC20 moduleAsset = module.asset();
        if (moduleAsset != asset) revert PositionModuleAssetMismatch(module, address(asset), address(moduleAsset));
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
        if (_msgSender() != positionAddress) _checkAuthority();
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
        address forwarder = trustedForwarder();
        if (forwarder == address(0)) {
            asset.safeTransferFrom(src, address(this), amount);
        } else {
            // Fronted by a PrimedForwarder: pull through the proxy so user allowances
            // target the user-facing proxy address, then funds move across to us.
            PrimedForwarder(payable(forwarder)).pullFrom(asset, src, amount);
        }
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received != amount) revert UnexpectedBalanceDelta(asset, amount, received);

        _mintFee(fee);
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

        _burn(_msgSender(), amount);

        // A self-transfer (the ETH unwrap path) leaves our own balance unchanged.
        if (target != address(this)) {
            uint256 targetBefore = asset.balanceOf(target);
            asset.safeTransfer(target, expected);
            uint256 targetDelta = asset.balanceOf(target) - targetBefore;
            if (targetDelta != expected) revert UnexpectedBalanceDelta(asset, expected, targetDelta);
        }
    }

    function withdraw(IERC20 asset, uint256 amount, address target) external nonReentrant returns (uint256) {
        return _withdrawAssets(asset, amount, target);
    }

    /// @notice Deposit native ETH: it is wrapped to WETH transparently and shares are
    ///         credited exactly as a same-sized WETH deposit would be.
    function depositEth(address target) external payable nonReentrant returns (uint256) {
        return _depositEth(target, msg.value);
    }

    function _depositEth(address target, uint256 amount) internal returns (uint256 minted) {
        address w = weth;
        if (w == address(0)) revert WethNotConfigured();
        IERC20 wethToken = IERC20(w);
        uint256 managed = managedAssets(wethToken);
        uint256 feeBits = margin[wethToken];
        if (feeBits == 0) revert MarginRequired(wethToken);
        if (feeBits > MAX_MARGIN) revert MarginTooLarge(wethToken);
        if (amount == 0) revert DepositAmountRequired();
        uint256 gross = (amount * totalSupply()) / managed;
        uint256 fee = gross >> feeBits;
        if (fee == 0) revert FeeRoundsToZero(wethToken);
        minted = gross - fee;
        uint256 beforeBalance = wethToken.balanceOf(address(this));
        IWETH(w).deposit{value: amount}();
        uint256 received = wethToken.balanceOf(address(this)) - beforeBalance;
        if (received != amount) revert UnexpectedBalanceDelta(wethToken, amount, received);
        _mintFee(fee);
        _mint(target, minted);
    }

    /// @notice Burn `amount` shares and receive the underlying value as native ETH:
    ///         the WETH withdrawal is unwrapped transparently.
    function withdrawEth(uint256 amount, address payable target) external nonReentrant returns (uint256 expected) {
        address w = weth;
        if (w == address(0)) revert WethNotConfigured();
        expected = _withdrawAssets(IERC20(w), amount, address(this));
        IWETH(w).withdraw(expected);
        (bool ok,) = target.call{value: expected}("");
        if (!ok) revert EthSendFailed();
    }

    /// @dev Plain ETH transfers auto-deposit (transparent wrapping); WETH's unwrap
    ///      sends during withdrawEth are accepted without re-depositing.
    receive() external payable {
        if (msg.sender == weth) return;
        _depositEth(_msgSender(), msg.value);
    }

    /// @dev The forwarder appends the 20-byte sender even to empty-calldata ETH sends,
    ///      so those arrive here (receive only fires for truly empty calldata). Only the
    ///      exact proxied-ETH shape auto-deposits; anything else reverts.
    fallback() external payable {
        if (msg.sender != trustedForwarder() || msg.data.length != 20) revert UnexpectedCall();
        _depositEth(_msgSender(), msg.value);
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

        _burn(_msgSender(), amount);

        uint256 beforeAllowance = asset.allowance(address(this), target);
        asset.forceApprove(target, beforeAllowance + expected);
        uint256 afterAllowance = asset.allowance(address(this), target);
        if (afterAllowance - beforeAllowance != expected) {
            revert UnexpectedAllowanceDelta(asset, expected, afterAllowance - beforeAllowance);
        }
    }

    function moduleMint(address target, uint256 amount) external override {
        _requireModule(_msgSender(), ModuleCapabilities.MINT_BURN);
        uint256 outstanding = moduleMintOutstanding + amount;
        if (outstanding > MODULE_MINT_CAP) {
            revert ModuleCapabilityMismatch(msg.sender, MODULE_MINT_CAP, outstanding);
        }
        moduleMintOutstanding = outstanding;
        _mint(target, amount);
    }

    function moduleBurn(address from, uint256 amount) external override {
        _requireModule(_msgSender(), ModuleCapabilities.MINT_BURN);
        _burn(from, amount);
        _releaseModuleMintCapacity(amount);
    }

    function moduleBurnFrom(address from, uint256 amount) external override {
        address module = _msgSender();
        _requireModule(module, ModuleCapabilities.MINT_BURN);
        _spendAllowance(from, module, amount);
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
