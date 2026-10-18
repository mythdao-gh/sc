// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {GovernanceAuthority} from "../../src/modules/GovernanceAuthority.sol";
import {UniswapFeeRelay, ISwapRouter} from "../../src/modules/UniswapFeeRelay.sol";
import {IFeeRelay} from "../../src/interfaces/IFeeRelay.sol";
import {MockUnderlying} from "../mocks/MockUnderlying.sol";

/// @dev Mock Uniswap V3 router: pays out 1:1 from its own payout-token inventory.
contract MockSwapRouter {
    function exactInputSingle(ISwapRouter.ExactInputSingleParams memory params)
        external
        payable
        returns (uint256 amountOut)
    {
        IERC20(params.tokenIn).transferFrom(msg.sender, address(this), params.amountIn);
        amountOut = params.amountIn; // 1:1 mock rate
        require(amountOut >= params.amountOutMinimum, "slippage");
        MockUnderlying(params.tokenOut).mint(params.recipient, amountOut);
    }
}

contract GovernanceAuthorityTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant GOVERNOR = address(0x6067);

    ModularTokenCore internal token;
    GovernanceAuthority internal gov;
    MockUnderlying internal underlying; // the core's margin asset
    MockUnderlying internal stakeToken; // the governance stake token (different token)

    function setUp() public {
        gov = new GovernanceAuthority();
        underlying = new MockUnderlying();
        stakeToken = new MockUnderlying();
        token = new ModularTokenCore(
            address(0),
            abi.encode(
                gov,
                abi.encode(stakeToken, GOVERNOR, IERC20(address(0)), address(0)),
                address(this),
                "Token",
                "TKN",
                address(0)
            )
        );
        vm.prank(GOVERNOR);
        token.addMargin(underlying, 3);
    }

    function _depositFees(uint256 amount) internal {
        // Generate fee revenue: deposit `amount` of underlying (fee = share >> 3).
        underlying.mint(address(token), 100 ether);
        underlying.mint(ALICE, amount);
        vm.startPrank(ALICE);
        underlying.approve(address(token), amount);
        token.deposit(underlying, amount, ALICE, ALICE);
        vm.stopPrank();
    }

    function test_claimConfiguresGovernance() public view {
        (IERC20 stake_, address governor_, IERC20 payout_,) = gov.configOf(address(token));
        assertEq(address(stake_), address(stakeToken));
        assertEq(governor_, GOVERNOR);
        assertEq(address(payout_), address(0), "direct mode: payout in the fee token");
        // The authority is its own fee recipient.
        assertEq(gov.feeRecipient(address(token)), address(gov));
    }

    function test_claimRejectsInvalidAndRepeat() public {
        vm.expectRevert(GovernanceAuthority.InvalidConfig.selector);
        gov.claim(abi.encode(IERC20(address(0)), GOVERNOR, IERC20(address(0)), address(0)));
        gov.claim(abi.encode(stakeToken, GOVERNOR, IERC20(address(0)), address(0)));
        vm.expectRevert(abi.encodeWithSelector(GovernanceAuthority.AlreadyClaimed.selector, address(this)));
        gov.claim(abi.encode(stakeToken, GOVERNOR, IERC20(address(0)), address(0)));
    }

    function test_governorOnlyAuthorization() public {
        assertTrue(gov.isAuthorized(address(token), GOVERNOR, bytes4(0xdeadbeef), ""));
        assertFalse(gov.isAuthorized(address(token), ALICE, bytes4(0xdeadbeef), ""));
        vm.prank(ALICE);
        vm.expectRevert();
        token.addMargin(underlying, 1);
    }

    function test_feeDistributionProRataByStake() public {
        // Alice stakes 75, Bob stakes 25.
        stakeToken.mint(ALICE, 75 ether);
        stakeToken.mint(BOB, 25 ether);
        vm.startPrank(ALICE);
        stakeToken.approve(address(gov), 75 ether);
        gov.stake(address(token), 75 ether);
        vm.stopPrank();
        vm.startPrank(BOB);
        stakeToken.approve(address(gov), 25 ether);
        gov.stake(address(token), 25 ether);
        vm.stopPrank();

        _depositFees(10 ether);
        uint256 fees = token.balanceOf(address(gov));
        assertGt(fees, 0, "fees accumulate at the authority");

        gov.distribute(address(token), 0);
        assertEq(gov.earned(address(token), ALICE), fees * 75 / 100);
        assertEq(gov.earned(address(token), BOB), fees * 25 / 100);

        // Claims pay out in the fee token directly (direct mode).
        uint256 aliceBefore = token.balanceOf(ALICE);
        vm.prank(ALICE);
        gov.getReward(address(token));
        assertEq(token.balanceOf(ALICE), aliceBefore + fees * 75 / 100);
        vm.prank(BOB);
        gov.getReward(address(token));
        assertEq(gov.earned(address(token), BOB), 0);
    }

    function test_unstakeReturnsStakeAndKeepsRewards() public {
        stakeToken.mint(ALICE, 10 ether);
        vm.startPrank(ALICE);
        stakeToken.approve(address(gov), 10 ether);
        gov.stake(address(token), 10 ether);
        vm.stopPrank();
        _depositFees(5 ether);
        gov.distribute(address(token), 0);
        vm.prank(ALICE);
        gov.unstake(address(token), 10 ether);
        assertEq(stakeToken.balanceOf(ALICE), 10 ether);
        assertGt(gov.earned(address(token), ALICE), 0, "rewards survive unstaking");
        vm.prank(ALICE);
        gov.getReward(address(token));
        assertEq(gov.earned(address(token), ALICE), 0);
    }

    function test_distributeRevertsWithoutStakers() public {
        _depositFees(1 ether);
        vm.expectRevert(GovernanceAuthority.NothingToDistribute.selector);
        gov.distribute(address(token), 0);
    }

    function test_relayConvertsFeesToStakeToken() public {
        // Relay mode: fees convert into the stake token via the (mock) Uniswap pool.
        MockSwapRouter router = new MockSwapRouter();
        UniswapFeeRelay relay = new UniswapFeeRelay(ISwapRouter(address(router)), 3000);
        vm.prank(GOVERNOR);
        gov.setFeeRoute(address(token), stakeToken, relay);

        stakeToken.mint(ALICE, 10 ether);
        vm.startPrank(ALICE);
        stakeToken.approve(address(gov), 10 ether);
        gov.stake(address(token), 10 ether);
        vm.stopPrank();

        _depositFees(10 ether);
        uint256 fees = token.balanceOf(address(gov));
        assertGt(fees, 0);

        gov.distribute(address(token), 0);
        // The core-token fees left the authority; stake-token rewards accrued 1:1.
        assertEq(token.balanceOf(address(gov)), 0);
        assertEq(gov.earned(address(token), ALICE), fees);

        vm.prank(ALICE);
        gov.getReward(address(token));
        assertEq(stakeToken.balanceOf(ALICE), fees, "paid in the stake token via the relay");
    }

    function test_governorOnlyFeeRouteAndGovernanceTransfer() public {
        vm.prank(ALICE);
        vm.expectRevert();
        gov.setFeeRoute(address(token), stakeToken, IFeeRelay(address(0)));
        vm.prank(GOVERNOR);
        gov.setGovernor(address(token), ALICE);
        assertTrue(gov.isAuthorized(address(token), ALICE, bytes4(0xdeadbeef), ""));
    }
}
