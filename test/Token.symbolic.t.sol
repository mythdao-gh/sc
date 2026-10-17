// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";
import {MockUnderlying} from "./mocks/MockUnderlying.sol";

contract TokenSymbolicTest is Test {
    address internal constant ALICE = address(0xA11CE);

    Token internal token;
    MockUnderlying internal underlying;

    function setUp() public {
        token = new Token(address(0), abi.encode(address(this), "Token", "TKN", address(0)));
        underlying = new MockUnderlying();
    }

    function prove_transferNeverInflatesSupply(uint256 amount) public {
        uint256 balance = token.balanceOf(address(this));
        vm.assume(amount <= balance);
        uint256 supplyBefore = token.totalSupply();

        token.transfer(ALICE, amount);

        assert(token.totalSupply() == supplyBefore);
        assert(token.balanceOf(ALICE) == amount);
        assert(token.balanceOf(address(this)) == balance - amount);
    }

    function prove_widthdrawUsesPreBurnExchangeRate(uint256 shares) public {
        uint256 supplyBefore = token.totalSupply();
        uint256 reserve = 10 ether;
        underlying.mint(address(token), reserve);
        vm.assume(shares > 0 && shares <= supplyBefore / 2);

        uint256 redeemed = token.widthdraw(underlying, shares, ALICE);
        uint256 expected = shares * reserve / supplyBefore;

        assert(redeemed == expected);
        assert(token.totalSupply() == supplyBefore - shares);
        assert(underlying.balanceOf(ALICE) == expected);
    }

    function prove_depositUsesPreDepositExchangeRate(uint256 amount) public {
        uint256 initialSupply = token.totalSupply();
        uint256 reserve = 10 ether;
        underlying.mint(address(token), reserve);
        underlying.mint(address(this), 100 ether);
        underlying.approve(address(token), type(uint256).max);
        token.addMargin(underlying, 3);
        vm.assume(amount >= 1 ether && amount <= 100 ether);

        uint256 minted = token.deposit(underlying, amount, ALICE, address(this));
        uint256 gross = amount * initialSupply / reserve;
        uint256 fee = gross >> 3;

        assert(minted == gross - fee);
        assert(token.totalSupply() == initialSupply + gross);
        assert(token.balanceOf(ALICE) == gross - fee);
    }
}
