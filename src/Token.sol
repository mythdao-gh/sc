// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.13;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {ERC20Crosschain} from "openzeppelin-contracts/contracts/token/ERC20/extensions/ERC20Crosschain.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {IWETH} from "./interfaces/IWETH.sol";

contract Token is ERC20Crosschain, Ownable {
    error AlreadyInitialized();
    error WethNotConfigured();
    error EthSendFailed();

    mapping(address => uint256) public margin;

    /// @notice Wrapped-native asset used for transparent ETH deposits/withdrawals.
    address public weth;

    // Name/symbol live in our own storage (not OZ ERC20's constructor-only fields) so
    // the proxy bootstrap path can set them in the proxy's storage context.
    string private _tokenName;
    string private _tokenSymbol;
    uint64 private _initialized;

    constructor(address owner, string memory name_, string memory symbol_, address weth_)
        ERC20("", "")
        CrosschainLinked(new Link[](0))
        Ownable(owner)
    {
        _initialized = 1; // lock this context (direct deploy, or proxy implementation)
        _tokenName = name_;
        _tokenSymbol = symbol_;
        weth = weth_;
        _mint(owner, 1_000_000_000_000_000_000);
    }

    /// @notice One-time initializer for the CREATE3 bootstrap-proxy path. Runs in the
    ///         proxy's storage context; `data` is abi.encode(owner, name, symbol, weth).
    function initialize(bytes calldata data) external {
        if (_initialized != 0) revert AlreadyInitialized();
        _initialized = 1;
        (address owner_, string memory name_, string memory symbol_, address weth_) =
            abi.decode(data, (address, string, string, address));
        _tokenName = name_;
        _tokenSymbol = symbol_;
        weth = weth_;
        _transferOwnership(owner_);
        _mint(owner_, 1_000_000_000_000_000_000);
    }

    function name() public view override returns (string memory) {
        return _tokenName;
    }

    function symbol() public view override returns (string memory) {
        return _tokenSymbol;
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

    function deposit(IERC20 token, uint256 amount, address target, address src) external returns (uint256 r) {
        r = toThis(token, amount);
        require(token.transferFrom(src, address(this), amount));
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
        _burn(msg.sender, amount);
        IWETH(w).withdraw(result);
        (bool ok,) = target.call{value: result}("");
        require(ok, EthSendFailed());
    }

    /// @dev Plain ETH transfers auto-deposit (transparent wrapping); WETH's unwrap
    ///      sends during withdrawEth are accepted without re-depositing.
    receive() external payable {
        if (msg.sender == weth) return;
        _depositEth(msg.sender, msg.value);
    }

    function widthdraw(IERC20 token, uint256 amount, address target) external returns (uint256 result) {
        result = fromThis(token, amount);
        _burn(msg.sender, amount);
        require(token.transfer(target, result));
    }

    function widthdrawApprove(IERC20 token, uint256 amount, address target) external returns (uint256 result) {
        result = fromThis(token, amount);
        _burn(msg.sender, amount);
        uint256 old = token.allowance(address(this), target);
        require(token.approve(target, 0));
        require(token.approve(target, result + old));
    }
}
