// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {ERC20Crosschain} from "openzeppelin-contracts/contracts/token/ERC20/extensions/ERC20Crosschain.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";

contract Token is ERC20Crosschain, Ownable {
    mapping(address => uint256) margin;
    constructor(
        address owner,
        string memory name,
        string memory symbol
    ) ERC20(name, symbol) CrosschainLinked(new Link[](0)) Ownable(owner) {
        _mint(owner, 1_000_000_000_000_000_000);
    }
    function addChain(address gateway, uint256 chainId) external onlyOwner {
        _setLink(
            gateway,
            InteroperableAddress.formatEvmV1(chainId, address(this)),
            true
        );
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
    function toThis(
        IERC20 token,
        uint256 amount
    ) internal view returns (uint256) {
        return (amount * totalSupply()) / token.balanceOf(address(this));
    }
    function fromThis(
        IERC20 token,
        uint256 amount
    ) internal view returns (uint256) {
        return (amount * token.balanceOf(address(this))) / totalSupply();
    }
    function deposit(
        IERC20 token,
        uint256 amount,
        address target,
        address src
    ) external returns (uint256 r) {
        require(token.transferFrom(src, address(this), amount));
        r = toThis(token, amount);
        require(margin[address(token)] != 0);
        uint256 fee = r >> margin[address(token)];
        require(fee != 0);
        r -= fee;
        _mint(owner(), fee);
        _mint(target, r);
    }
    function widthdraw(
        IERC20 token,
        uint256 amount,
        address target
    ) external returns (uint256 result) {
        _burn(msg.sender, amount);
        result = fromThis(token, amount);
        require(token.transfer(target, fromThis(token, amount)));
    }
    function widthdrawApprove(
        IERC20 token,
        uint256 amount,
        address target
    ) external returns (uint256 result) {
        _burn(msg.sender, amount);
        uint256 old = token.allowance(address(this), target);
        result = fromThis(token, amount);
        require(token.approve(target, 0));
        require(token.approve(target, result + old));
    }
}
