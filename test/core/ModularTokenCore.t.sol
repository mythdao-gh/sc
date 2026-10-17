// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {OwnedAuthority} from "../../src/modules/OwnedAuthority.sol";
import {MockPositionModule} from "../../src/modules/MockPositionModule.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {ModuleCapabilities} from "../../src/interfaces/IModule.sol";
import {MockUnderlying} from "../mocks/MockUnderlying.sol";
import {ShortTransferToken} from "../mocks/ShortTransferToken.sol";

contract MintBurnModule {
    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.MINT_BURN;
    }
}

contract PositionOnlyModule {
    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.POSITION_MANAGER;
    }
}

contract ModularTokenCoreTest is Test {
    address internal constant ALICE = address(0xA11CE);

    ModularTokenCore internal token;
    MockUnderlying internal underlying;
    MockPositionModule internal position;
    MintBurnModule internal bridge;

    function setUp() public {
        token = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Token", "TKN", address(0))
        );
        underlying = new MockUnderlying();
        position = new MockPositionModule(underlying);
        bridge = new MintBurnModule();
    }

    function test_registerModuleStoresCapabilities() public {
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
        assertEq(token.moduleCapabilities(address(bridge)), ModuleCapabilities.MINT_BURN);
    }

    function test_registerModuleRejectsCapabilityMismatch() public {
        vm.expectRevert();
        token.registerModule(address(bridge), ModuleCapabilities.POSITION_MANAGER);
    }

    function test_moduleMintRequiresCapability() public {
        vm.expectRevert();
        token.moduleMint(ALICE, 1 ether);
    }

    function test_moduleMintHonoursCap() public {
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
        vm.prank(address(bridge));
        token.moduleMint(ALICE, 1 ether);
        assertEq(token.balanceOf(ALICE), 1 ether);
        uint256 cap = token.MODULE_MINT_CAP();
        vm.prank(address(bridge));
        vm.expectRevert();
        token.moduleMint(ALICE, cap - 1 ether + 1);
    }

    function test_managedAssetsIncludePosition() public {
        token.registerPositionModule(underlying, position);
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 4 ether);
        position.setYield(1 ether);
        assertEq(token.managedAssets(underlying), 11 ether);
        position.setLoss(2 ether);
        assertEq(token.managedAssets(underlying), 9 ether);
    }

    function test_allocateMovesIdleAssetsIntoPosition() public {
        token.registerPositionModule(underlying, position);
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 4 ether);
        assertEq(underlying.balanceOf(address(token)), 6 ether);
        assertEq(underlying.balanceOf(address(position)), 4 ether);
        assertEq(token.managedAssets(underlying), 10 ether);
    }

    function test_depositUsesManagedAssetsBeforeTransfer() public {
        token.registerPositionModule(underlying, position);
        token.addMargin(underlying, 3);
        underlying.mint(address(token), 20 ether);
        token.allocate(underlying, 10 ether);
        underlying.mint(address(this), 1 ether);
        underlying.approve(address(token), 1 ether);

        uint256 gross = 1 ether * token.totalSupply() / 20 ether;
        uint256 fee = gross >> 3;
        uint256 minted = token.deposit(underlying, 1 ether, ALICE, address(this));

        assertEq(minted, gross - fee);
        assertEq(token.balanceOf(address(this)), token.totalSupply() - gross + fee);
    }

    function test_withdrawSourcesShortfallFromPosition() public {
        token.registerPositionModule(underlying, position);
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 6 ether);
        uint256 expected = 0.1 ether * 10 ether / token.totalSupply();

        uint256 received = token.withdraw(underlying, 0.1 ether, ALICE);

        assertEq(received, expected);
        assertEq(underlying.balanceOf(ALICE), expected);
        assertEq(underlying.balanceOf(address(token)), 4 ether - expected + 0);
    }

    function test_withdrawRevertsWhenTransferIsShort() public {
        ShortTransferToken shorty = new ShortTransferToken();
        ModularTokenCore shortToken = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Short", "SHORT", address(0))
        );
        MockPositionModule shortPosition = new MockPositionModule(shorty);
        shortToken.registerPositionModule(shorty, shortPosition);
        shorty.mint(address(shortToken), 10 ether);
        shortToken.addMargin(shorty, 3);
        shorty.setShortfall(1);
        vm.expectRevert();
        shortToken.withdraw(shorty, 0.1 ether, ALICE);
    }

    function test_withdrawApproveAddsExpectedAllowance() public {
        token.registerPositionModule(underlying, position);
        underlying.mint(address(token), 10 ether);
        uint256 expected = 0.1 ether * 10 ether / token.totalSupply();

        uint256 result = token.withdrawApprove(underlying, 0.1 ether, ALICE);

        assertEq(result, expected);
        assertEq(underlying.allowance(address(token), ALICE), expected);
    }
}

contract ModularTokenCoreEthWrapTest is Test {
    address internal constant ALICE = address(0xA11CE);

    ModularTokenCore internal token;
    MockWETH internal weth;

    function setUp() public {
        weth = new MockWETH();
        token = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Token", "TKN", address(weth))
        );
        token.addMargin(weth, 3);
        weth.deposit{value: 10 ether}();
        weth.transfer(address(token), 10 ether);
        vm.deal(ALICE, 100 ether);
    }

    function test_depositEthWrapsAndCreditsShares() public {
        uint256 expectedGross = 1 ether * token.totalSupply() / 10 ether;
        uint256 fee = expectedGross >> 3;
        vm.prank(ALICE);
        uint256 minted = token.depositEth{value: 1 ether}(ALICE);
        assertEq(minted, expectedGross - fee);
        assertEq(token.balanceOf(ALICE), expectedGross - fee);
        assertEq(weth.balanceOf(address(token)), 11 ether);
        assertEq(token.managedAssets(weth), 11 ether);
    }

    function test_withdrawEthUnwrapsToNativeEth() public {
        vm.prank(ALICE);
        token.depositEth{value: 1 ether}(ALICE);
        uint256 shares = token.balanceOf(ALICE);
        uint256 expected = shares * token.managedAssets(weth) / token.totalSupply();
        uint256 before = ALICE.balance;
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
    }

    function test_wethUnwrapSendIsNotRedeposited() public {
        uint256 supplyBefore = token.totalSupply();
        vm.prank(address(weth));
        (bool ok,) = address(token).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(token.totalSupply(), supplyBefore, "unwrap send must not mint shares");
    }

    function test_ethPathsRevertWithoutWeth() public {
        ModularTokenCore bare = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Bare", "BARE", address(0))
        );
        vm.expectRevert(ModularTokenCore.WethNotConfigured.selector);
        bare.depositEth{value: 1 ether}(ALICE);
        vm.expectRevert(ModularTokenCore.WethNotConfigured.selector);
        bare.withdrawEth(1, payable(ALICE));
    }
}
