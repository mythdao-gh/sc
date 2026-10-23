// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.13;

import {ERC20Upgradeable} from "openzeppelin-contracts-upgradeable/contracts/token/ERC20/ERC20Upgradeable.sol";
import {ERC20CrosschainUpgradeable} from "openzeppelin-contracts-upgradeable/contracts/token/ERC20/extensions/ERC20CrosschainUpgradeable.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {CrosschainLinkedUpgradeable} from "openzeppelin-contracts-upgradeable/contracts/crosschain/CrosschainLinkedUpgradeable.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {Context} from "openzeppelin-contracts/contracts/utils/Context.sol";
import {ERC2771ContextUpgradeable} from "openzeppelin-contracts/contracts/metatx/ERC2771ContextUpgradeable.sol";
import {Initializable} from "openzeppelin-contracts-upgradeable/contracts/proxy/utils/Initializable.sol";
import {OwnableUpgradeable} from "openzeppelin-contracts-upgradeable/contracts/proxy/access/OwnableUpgradeable.sol";
import {IWETH} from "./interfaces/IWETH.sol";
import {PrimedForwarder} from "./utils/PrimedForwarder.sol";

contract Token is ERC20Crosschain, OwnableUpgradeable, ERC2771ContextUpgradeable {
    error WethNotConfigured();
    error EthSendFailed();
    error WethAlreadySet();

    event WethSet(address indexed weth);
    error UnexpectedCall();

    address _forwarder;

    mapping(address => uint256) public margin;

    /// @notice Wrapped-native asset used for transparent ETH deposits/withdrawals.
    address public weth;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() ERC2771ContextUpgradeable(address(0)){
        _disableInitializers();
    }


    /// @param forwarder The PrimedForwarder proxy fronting this token (address(0) for
    ///        direct deployments). When set, calls arriving through the proxy carry the
    ///        original sender as a calldata suffix (ERC-2771).
    /// @param config_ abi.encode(owner, name, symbol, weth) — primed through the proxy.
    function initialize(address forwarder, bytes memory config_) external initializer
    {
        __ERC20_init(_nameOf(config_), _symbolOf(config_));
        __CrosschainLinked_init(new Link[](0));
        __Ownable_init(_ownerOf(config_));
        _forwarder = forwarder;
        weth = _wethOf(config_);
        _mint(_ownerOf(config_), 1_000_000_000_000_000_000);
    }

    function trustedForwarder() public view override returns (address) {
        return _forwarder;
    }

    function _ownerOf(bytes memory config_) internal pure returns (address owner_) {
        (owner_,,,) = abi.decode(config_, (address, string, string, address));
    }

    function _nameOf(bytes memory config_) internal pure returns (string memory name_) {
        (, name_,,) = abi.decode(config_, (address, string, string, address));
    }

    function _symbolOf(bytes memory config_) internal pure returns (string memory symbol_) {
        (,, symbol_,) = abi.decode(config_, (address, string, string, address));
    }

    function _wethOf(bytes memory config_) internal pure returns (address weth_) {
        (,,, weth_) = abi.decode(config_, (address, string, string, address));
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

    /// @notice Enable ETH wrapping by pointing at the chain's WETH. One-way: the default
    ///         deployment is byte-identical on every chain (no WETH primed); the owner
    ///         opts in later, or the deploy script primes it when DIFFERENT_PER_CHAIN=1.
    function setWeth(address weth_) external onlyOwner {
        if (weth != address(0)) revert WethAlreadySet();
        if (weth_ == address(0)) revert WethNotConfigured();
        weth = weth_;
        emit WethSet(weth_);
    }

    function addChain(address gateway, uint256 chainId) external onlyOwner {
        _setLink(gateway, InteroperableAddress.formatEvmV1(chainId, address(this)), true);
    }

    function addMargin(IERC20 token, uint256 amount) external onlyOwner {
        margin[address(token)] += amount;
    }

    function subMargin(IERC20 token, uint256 amount) external onlyOwner {
        if (amount > margin[address(token)]) {
            margin[address(token)] = 0;
        } else {
            margin[address(token)] -= amount;
        }
    }

    function toThis(IERC20 token, uint256 amount) internal view returns (uint256) {
        return (amount * totalSupply()) / token.balanceOf(address(this));
    }

    function fromThis(IERC20 token, uint256 amount) internal view returns (uint256) {
        return (amount * token.balanceOf(address(this))) / totalSupply();
    }

    /// @dev Pulls `amount` of `token` from `src`: directly for standalone deployments, or
    ///      through the proxy (allowances target the user-facing proxy address) when
    ///      fronted by a PrimedForwarder.
    function _pull(IERC20 token, uint256 amount, address src) internal {
        address forwarder = trustedForwarder();
        if (forwarder == address(0)) {
            require(token.transferFrom(src, address(this), amount));
        } else {
            PrimedForwarder(payable(forwarder)).pullFrom(token, src, amount);
        }
    }

    function deposit(IERC20 token, uint256 amount, address target, address src) external returns (uint256 r) {
        r = toThis(token, amount);
        _pull(token, amount, src);
        require(margin[address(token)] != 0);
        uint256 fee = r >> margin[address(token)];
        require(fee != 0);
        r -= fee;
        _mint(owner(), fee);
        _mint(target, r);
    }

    /// @notice Deposit native ETH: it is wrapped to WETH transparently and shares are
    ///         credited exactly as a same-sized WETH deposit would be.
    function depositEth(address target) external payable returns (uint256 r) {
        return _depositEth(target, msg.value);
    }

    function _depositEth(address target, uint256 amount) internal returns (uint256 r) {
        address w = weth;
        require(w != address(0), WethNotConfigured());
        IERC20 wethToken = IERC20(w);
        r = toThis(wethToken, amount);
        IWETH(w).deposit{value: amount}();
        require(margin[w] != 0);
        uint256 fee = r >> margin[w];
        require(fee != 0);
        r -= fee;
        _mint(owner(), fee);
        _mint(target, r);
    }

    /// @notice Burn `amount` shares and receive the underlying value as native ETH:
    ///         the WETH withdrawal is unwrapped transparently.
    function withdrawEth(uint256 amount, address payable target) external returns (uint256 result) {
        address w = weth;
        require(w != address(0), WethNotConfigured());
        result = fromThis(IERC20(w), amount);
        _burn(_msgSender(), amount);
        IWETH(w).withdraw(result);
        (bool ok,) = target.call{value: result}("");
        require(ok, EthSendFailed());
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

    function widthdraw(IERC20 token, uint256 amount, address target) external returns (uint256 result) {
        result = fromThis(token, amount);
        _burn(_msgSender(), amount);
        require(token.transfer(target, result));
    }

    function widthdrawApprove(IERC20 token, uint256 amount, address target) external returns (uint256 result) {
        result = fromThis(token, amount);
        _burn(_msgSender(), amount);
        uint256 old = token.allowance(address(this), target);
        require(token.approve(target, 0));
        require(token.approve(target, result + old));
    }
}
