// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";
import {FalseApproveToken} from "./mocks/FalseApproveToken.sol";
import {MockUnderlying} from "./mocks/MockUnderlying.sol";
import {MockWETH} from "./mocks/MockWETH.sol";

contract TokenTest is Test {
    address internal constant ALICE = address(0xA11CE);

    Token internal token;
    MockUnderlying internal underlying;

    function setUp() public {
        token = new Token(address(0), abi.encode(address(this), "Token", "TKN", address(0)));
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

contract TokenEthWrapTest is Test {
    address internal constant ALICE = address(0xA11CE);

    Token internal token;
    MockWETH internal weth;

    function setUp() public {
        weth = new MockWETH();
        token = new Token(address(0), abi.encode(address(this), "Token", "TKN", address(weth)));
        token.addMargin(weth, 3);
        // Seed reserves so the exchange rate is defined.
        weth.deposit{value: 10 ether}();
        weth.transfer(address(token), 10 ether);
        vm.deal(ALICE, 100 ether);
    }

    function test_depositEthWrapsAndCreditsShares() public {
        uint256 expected = 1 ether * token.totalSupply() / 10 ether;
        uint256 fee = expected >> 3;
        vm.prank(ALICE);
        uint256 minted = token.depositEth{value: 1 ether}(ALICE);
        assertEq(minted, expected - fee);
        assertEq(weth.balanceOf(address(token)), 11 ether);
        assertEq(token.balanceOf(ALICE), expected - fee);
    }

    function test_withdrawEthUnwrapsToNativeEth() public {
        vm.prank(ALICE);
        token.depositEth{value: 1 ether}(ALICE);
        uint256 shares = token.balanceOf(ALICE);
        uint256 before = ALICE.balance;
        uint256 expected = shares * weth.balanceOf(address(token)) / token.totalSupply();
        vm.prank(ALICE);
        uint256 out = token.withdrawEth(shares, payable(ALICE));
        assertEq(out, expected);
        assertGt(out, 0);
        assertEq(ALICE.balance, before + out);
        assertEq(weth.balanceOf(ALICE), 0, "ALICE holds native ETH, not WETH");
    }

    function test_receiveAutoDeposits() public {
        vm.prank(ALICE);
        (bool ok,) = address(token).call{value: 1 ether}("");
        assertTrue(ok);
        assertGt(token.balanceOf(ALICE), 0, "plain ETH send auto-deposits");
        assertEq(weth.balanceOf(address(token)), 11 ether);
    }

    function test_wethUnwrapSendIsNotRedeposited() public {
        // Simulate WETH's unwrap send landing in receive(): no auto-deposit.
        uint256 supplyBefore = token.totalSupply();
        vm.prank(address(weth));
        (bool ok,) = address(token).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(token.totalSupply(), supplyBefore, "unwrap send must not mint shares");
    }

    function test_ethPathsRevertWithoutWeth() public {
        Token bare = new Token(address(0), abi.encode(address(this), "Bare", "BARE", address(0)));
        vm.expectRevert(Token.WethNotConfigured.selector);
        bare.depositEth{value: 1 ether}(ALICE);
        vm.expectRevert(Token.WethNotConfigured.selector);
        bare.withdrawEth(1, payable(ALICE));
    }
}

contract TokenSetWethTest is Test {
    address internal constant ALICE = address(0xA11CE);

    function test_setWethEnablesEthWrappingOnce() public {
        // Deployed without WETH (the default chain-stable configuration).
        MockWETH weth = new MockWETH();
        Token token = new Token(address(0), abi.encode(address(this), "Token", "TKN", address(0)));
        vm.expectRevert(Token.WethNotConfigured.selector);
        token.depositEth{value: 1 ether}(ALICE);

        // The owner enables it later.
        token.setWeth(address(weth));
        assertEq(token.weth(), address(weth));

        // Enable-once: no rebinding (would break reserve accounting).
        vm.expectRevert(Token.WethAlreadySet.selector);
        token.setWeth(address(weth));

        // Strangers cannot set it.
        Token bare = new Token(address(0), abi.encode(address(this), "B", "B", address(0)));
        vm.prank(ALICE);
        vm.expectRevert();
        bare.setWeth(address(weth));
    }
}
