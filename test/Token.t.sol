// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";
import {FalseApproveToken} from "./mocks/FalseApproveToken.sol";
import {MockUnderlying} from "./mocks/MockUnderlying.sol";

contract TokenTest is Test {
    address internal constant ALICE = address(0xA11CE);

    Token internal token;
    MockUnderlying internal underlying;

    function setUp() public {
        token = new Token(address(this), "Token", "TKN");
        underlying = new MockUnderlying();
    }

    function test_constructorMintsInitialSupplyToOwner() public view {
        assertEq(token.owner(), address(this));
        assertEq(token.name(), "Token");
        assertEq(token.symbol(), "TKN");
        assertEq(token.decimals(), 18);
        assertEq(token.totalSupply(), 1_000_000_000_000_000_000);
        assertEq(token.balanceOf(address(this)), token.totalSupply());
    }

    function test_depositMintsAtPreDepositExchangeRate() public {
        uint256 initialSupply = token.totalSupply();
        uint256 reserveBefore = 10 ether;
        uint256 depositAmount = 1 ether;
        uint256 grossShares = depositAmount * initialSupply / reserveBefore;
        uint256 fee = grossShares >> 3;

        underlying.mint(address(token), reserveBefore);
        underlying.mint(address(this), depositAmount);
        underlying.approve(address(token), depositAmount);
        token.addMargin(underlying, 3);

        uint256 minted = token.deposit(underlying, depositAmount, ALICE, address(this));

        assertEq(minted, grossShares - fee);
        assertEq(token.balanceOf(ALICE), grossShares - fee);
        assertEq(token.balanceOf(address(this)), initialSupply + fee);
        assertEq(underlying.balanceOf(address(token)), reserveBefore + depositAmount);
        assertEq(token.totalSupply(), initialSupply + grossShares);
    }

    function test_widthdrawRedeemsAtPreBurnExchangeRate() public {
        uint256 initialSupply = token.totalSupply();
        uint256 reserve = 10 ether;
        uint256 shares = 0.1 ether;
        uint256 expectedUnderlying = shares * reserve / initialSupply;
        underlying.mint(address(token), reserve);

        uint256 redeemed = token.widthdraw(underlying, shares, ALICE);

        assertEq(redeemed, expectedUnderlying);
        assertEq(underlying.balanceOf(ALICE), expectedUnderlying);
        assertEq(token.totalSupply(), initialSupply - shares);
    }

    function test_widthdrawApproveUsesPreBurnExchangeRate() public {
        uint256 initialSupply = token.totalSupply();
        uint256 reserve = 10 ether;
        uint256 shares = 0.1 ether;
        uint256 initialAllowance = 0.25 ether;
        uint256 expectedUnderlying = shares * reserve / initialSupply;
        underlying.mint(address(token), reserve);
        vm.prank(address(token));
        underlying.approve(ALICE, initialAllowance);

        uint256 approved = token.widthdrawApprove(underlying, shares, ALICE);

        assertEq(approved, expectedUnderlying);
        assertEq(underlying.allowance(address(token), ALICE), initialAllowance + expectedUnderlying);
        assertEq(token.totalSupply(), initialSupply - shares);
    }

    function testFuzz_transferPreservesSupply(address recipient, uint256 amount) public {
        vm.assume(recipient != address(0));
        vm.assume(recipient != address(this));
        amount = bound(amount, 0, token.balanceOf(address(this)));
        uint256 supplyBefore = token.totalSupply();
        uint256 ownerBefore = token.balanceOf(address(this));
        uint256 recipientBefore = token.balanceOf(recipient);

        token.transfer(recipient, amount);

        assertEq(token.totalSupply(), supplyBefore);
        assertEq(token.balanceOf(address(this)), ownerBefore - amount);
        assertEq(token.balanceOf(recipient), recipientBefore + amount);
    }

    function testFuzz_depositKeepsExchangeRate(uint256 reserve, uint256 amount, uint8 marginBits) public {
        reserve = bound(reserve, 1 ether, 1_000 ether);
        amount = bound(amount, 1 ether, 100 ether);
        marginBits = uint8(bound(marginBits, 1, 8));

        uint256 initialSupply = token.totalSupply();
        underlying.mint(address(token), reserve);
        underlying.mint(address(this), amount);
        underlying.approve(address(token), amount);
        token.addMargin(underlying, marginBits);

        uint256 grossShares = amount * initialSupply / reserve;
        uint256 fee = grossShares >> marginBits;
        vm.assume(fee > 0);

        uint256 minted = token.deposit(underlying, amount, ALICE, address(this));

        assertEq(minted, grossShares - fee);
        assertEq(token.totalSupply(), initialSupply + grossShares);
        assertEq(token.balanceOf(address(this)), initialSupply + fee);
        assertEq(token.balanceOf(ALICE), grossShares - fee);
    }

    function testFuzz_widthdrawPreservesExchangeRate(uint256 reserve, uint256 shares) public {
        reserve = bound(reserve, 1 ether, 1_000 ether);
        shares = bound(shares, 1, token.totalSupply() / 2);
        uint256 initialSupply = token.totalSupply();
        underlying.mint(address(token), reserve);
        uint256 expectedUnderlying = shares * reserve / initialSupply;

        uint256 redeemed = token.widthdraw(underlying, shares, ALICE);

        assertEq(redeemed, expectedUnderlying);
        assertEq(token.totalSupply(), initialSupply - shares);
        assertEq(underlying.balanceOf(ALICE), expectedUnderlying);
    }

    function testFuzz_widthdrawApprovePreservesExchangeRate(uint256 reserve, uint256 shares, uint256 oldAllowance)
        public
    {
        reserve = bound(reserve, 1 ether, 1_000 ether);
        shares = bound(shares, 1, token.totalSupply() / 2);
        oldAllowance = bound(oldAllowance, 0, 1_000 ether);
        uint256 initialSupply = token.totalSupply();
        underlying.mint(address(token), reserve);
        vm.prank(address(token));
        underlying.approve(ALICE, oldAllowance);
        uint256 expectedUnderlying = shares * reserve / initialSupply;

        uint256 approved = token.widthdrawApprove(underlying, shares, ALICE);

        assertEq(approved, expectedUnderlying);
        assertEq(underlying.allowance(address(token), ALICE), oldAllowance + expectedUnderlying);
        assertEq(token.totalSupply(), initialSupply - shares);
    }

    function test_depositRevertsWithoutMargin() public {
        underlying.mint(address(token), 10 ether);
        underlying.mint(address(this), 1 ether);
        underlying.approve(address(token), 1 ether);

        vm.expectRevert();
        token.deposit(underlying, 1 ether, ALICE, address(this));
    }

    function test_depositRevertsWhenFeeRoundsToZero() public {
        underlying.mint(address(token), 10 ether);
        underlying.mint(address(this), 1 ether);
        underlying.approve(address(token), 1 ether);
        token.addMargin(underlying, 60);

        vm.expectRevert();
        token.deposit(underlying, 1 ether, ALICE, address(this));
    }

    function test_addMarginAccumulates() public {
        uint256 initialSupply = token.totalSupply();
        uint256 reserve = 10 ether;
        uint256 depositAmount = 1 ether;
        uint256 grossShares = depositAmount * initialSupply / reserve;

        underlying.mint(address(token), reserve);
        underlying.mint(address(this), depositAmount);
        underlying.approve(address(token), depositAmount);
        token.addMargin(underlying, 3);
        token.addMargin(underlying, 3);

        uint256 fee = grossShares >> 6;
        uint256 minted = token.deposit(underlying, depositAmount, ALICE, address(this));

        assertEq(minted, grossShares - fee);
        assertEq(token.balanceOf(address(this)), initialSupply + fee);
    }

    function test_subMarginSubtractsWithoutClamping() public {
        uint256 initialSupply = token.totalSupply();
        uint256 reserve = 10 ether;
        uint256 depositAmount = 1 ether;
        uint256 grossShares = depositAmount * initialSupply / reserve;

        underlying.mint(address(token), reserve);
        underlying.mint(address(this), depositAmount);
        underlying.approve(address(token), depositAmount);
        token.addMargin(underlying, 5);
        token.subMargin(underlying, 2);

        uint256 fee = grossShares >> 3;
        uint256 minted = token.deposit(underlying, depositAmount, ALICE, address(this));

        assertEq(minted, grossShares - fee);
        assertEq(token.balanceOf(address(this)), initialSupply + fee);
    }

    function test_subMarginClampsAtZero() public {
        token.addMargin(underlying, 3);
        token.subMargin(underlying, 10);

        underlying.mint(address(token), 10 ether);
        underlying.mint(address(this), 1 ether);
        underlying.approve(address(token), 1 ether);
        vm.expectRevert();
        token.deposit(underlying, 1 ether, ALICE, address(this));
    }

    function test_widthdrawApproveRevertsWhenResetApproveFails() public {
        FalseApproveToken rejecting = new FalseApproveToken();
        rejecting.mint(address(token), 10 ether);

        vm.expectRevert();
        token.widthdrawApprove(rejecting, 1 ether, ALICE);
    }

    function testFuzz_onlyOwnerFunctionsRejectNonOwner(address caller, uint256 amount) public {
        vm.assume(caller != address(this));
        vm.startPrank(caller);
        vm.expectRevert();
        token.addMargin(underlying, amount);
        vm.expectRevert();
        token.subMargin(underlying, amount);
        vm.stopPrank();
    }
}
