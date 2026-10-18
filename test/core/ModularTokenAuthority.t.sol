// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IAuthorityModule} from "../../src/interfaces/IAuthorityModule.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {OwnedAuthority} from "../../src/modules/OwnedAuthority.sol";
import {NullAuthority} from "../../src/modules/NullAuthority.sol";
import {RoleAuthority} from "../../src/modules/RoleAuthority.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {MockPositionModule} from "../../src/modules/MockPositionModule.sol";
import {ModuleCapabilities} from "../../src/interfaces/IModule.sol";
import {MockUnderlying} from "../mocks/MockUnderlying.sol";

contract MintBurnModule {
    function moduleCapabilities() external pure returns (uint256) {
        return ModuleCapabilities.MINT_BURN;
    }
}

contract ModularTokenAuthorityTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant MULTISIG = address(0x44715);

    OwnedAuthority internal authority;
    NullAuthority internal nullAuthority;
    ModularTokenCore internal token;
    MockUnderlying internal underlying;
    MockPositionModule internal position;

    function setUp() public {
        authority = new OwnedAuthority();
        nullAuthority = new NullAuthority();
        token = new ModularTokenCore(
            address(0), abi.encode(authority, abi.encode(address(this)), address(this), "Token", "TKN", address(0))
        );
        underlying = new MockUnderlying();
        position = new MockPositionModule(underlying);
    }

    function test_constructorRejectsEoaAuthority() public {
        vm.expectRevert();
        new ModularTokenCore(
            address(0),
            abi.encode(IAuthorityModule(ALICE), abi.encode(address(this)), address(this), "X", "X", address(0))
        );
    }

    function test_constructorRejectsZeroInitialHolder() public {
        vm.expectRevert();
        new ModularTokenCore(
            address(0), abi.encode(authority, abi.encode(address(0)), address(0), "X", "X", address(0))
        );
    }

    function test_initialSupplyToHolderAndFeeRecipientFromAuthority() public view {
        assertEq(token.balanceOf(address(this)), token.totalSupply());
        // Fees route through the authority module: OwnedAuthority pays the owner.
        assertEq(authority.feeRecipient(address(token)), address(this));
    }

    function test_adminOpsRequireAuthority() public {
        vm.startPrank(ALICE);
        vm.expectRevert();
        token.addMargin(underlying, 3);
        vm.expectRevert();
        token.registerModule(address(position), ModuleCapabilities.POSITION_MANAGER);
        vm.expectRevert();
        token.setWeth(ALICE);
        vm.expectRevert();
        token.finalizeModuleSet();
        vm.expectRevert();
        token.setAuthority(nullAuthority, "");
        vm.stopPrank();
    }

    function test_multisigAuthorityOwnerCanAdminister() public {
        OwnedAuthority multisigAuthority = new OwnedAuthority();
        ModularTokenCore multisigToken = new ModularTokenCore(
            address(0), abi.encode(multisigAuthority, abi.encode(MULTISIG), MULTISIG, "Token", "TKN", address(0))
        );
        vm.prank(MULTISIG);
        multisigToken.addMargin(underlying, 3);
        assertEq(multisigToken.margin(underlying), 3);
    }

    function test_sharedAuthorityIsolatesCoreOwners() public {
        // One authority deployment serves both cores with different owners.
        ModularTokenCore other = new ModularTokenCore(
            address(0), abi.encode(authority, abi.encode(ALICE), ALICE, "Other", "OTHR", address(0))
        );
        assertEq(authority.ownerOf(address(token)), address(this));
        assertEq(authority.ownerOf(address(other)), ALICE);

        // Each owner administers only its own core.
        vm.prank(ALICE);
        other.addMargin(underlying, 5);
        assertEq(other.margin(underlying), 5);
        assertEq(token.margin(underlying), 0);

        vm.prank(ALICE);
        vm.expectRevert();
        token.addMargin(underlying, 5);
    }

    function test_claimIsFirstWriteWins() public {
        // The constructor already claimed this core; a second claim must fail.
        vm.prank(address(token));
        vm.expectRevert();
        authority.claim(abi.encode(ALICE));
    }

    function test_unclaimedCoreIsLocked() public {
        // An authority that never saw a claim for this core authorizes nothing.
        OwnedAuthority fresh = new OwnedAuthority();
        vm.expectRevert();
        fresh.isAuthorized(address(token), address(this), bytes4(0xdeadbeef), "");
    }

    function test_authorityRotationTransfersPower() public {
        OwnedAuthority next = new OwnedAuthority();
        token.setAuthority(next, abi.encode(ALICE));

        vm.expectRevert();
        token.addMargin(underlying, 3);
        vm.prank(ALICE);
        token.addMargin(underlying, 3);
        assertEq(token.margin(underlying), 3);
    }

    function test_setAuthorityRejectsZeroAndEoa() public {
        vm.expectRevert();
        token.setAuthority(IAuthorityModule(address(0)), "");
        vm.expectRevert();
        token.setAuthority(IAuthorityModule(ALICE), "");
    }

    function test_finalizeFreezesModuleRegistration() public {
        token.registerPositionModule(underlying, position);
        token.finalizeModuleSet();
        assertTrue(token.moduleSetFinalized());

        MockPositionModule otherPosition = new MockPositionModule(underlying);
        vm.expectRevert();
        token.registerPositionModule(underlying, otherPosition);
        MintBurnModule otherModule = new MintBurnModule();
        vm.expectRevert();
        token.registerModule(address(otherModule), ModuleCapabilities.MINT_BURN);
        vm.expectRevert();
        token.finalizeModuleSet();
    }

    function test_finalizeRejectsUnhealthyPositionModule() public {
        token.registerPositionModule(underlying, position);
        underlying.mint(address(token), 1 ether);
        token.allocate(underlying, 1 ether);
        // A position module that can answer its health check finalizes fine.
        position.setYield(2 ether);
        token.finalizeModuleSet();

        // A broken module (totalAssets reverts) cannot be locked in.
        ModularTokenCore sick = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Sick", "SICK", address(0))
        );
        MockPositionModule broken = new MockPositionModule(underlying);
        sick.registerPositionModule(underlying, broken);
        broken.setBroken(true);
        vm.expectRevert();
        sick.finalizeModuleSet();
    }

    function test_marginStaysTunableAfterFinalize() public {
        token.finalizeModuleSet();
        token.addMargin(underlying, 3);
        token.subMargin(underlying, 1);
        assertEq(token.margin(underlying), 2);
    }

    function test_renunciationIsIrreversibleAndModulesKeepWorking() public {
        token.registerPositionModule(underlying, position);
        token.addMargin(underlying, 3);
        underlying.mint(address(token), 10 ether);
        underlying.mint(ALICE, 10 ether);
        token.finalizeModuleSet();

        token.setAuthority(nullAuthority, "");

        // Authority-gated functions are dead, including further rotation.
        vm.expectRevert();
        token.addMargin(underlying, 1);
        vm.expectRevert();
        token.setAuthority(authority, "");
        vm.expectRevert();
        token.setWeth(ALICE);

        // User flows are untouched.
        vm.startPrank(ALICE);
        underlying.approve(address(token), 1 ether);
        uint256 minted = token.deposit(underlying, 1 ether, ALICE, ALICE);
        assertGt(minted, 0);
        uint256 received = token.withdraw(underlying, minted / 2, ALICE);
        assertGt(received, 0);
        vm.stopPrank();

        // The position module can still allocate its own asset.
        vm.prank(address(position));
        token.allocate(underlying, 1 ether);
        assertEq(underlying.balanceOf(address(position)), 1 ether);
    }

    function testFuzz_arbitraryCallersRejectedInBothModes(address caller) public {
        vm.assume(caller != address(this));
        token.registerPositionModule(underlying, position);
        token.addMargin(underlying, 3);

        vm.startPrank(caller);
        vm.expectRevert();
        token.addMargin(underlying, 1);
        vm.expectRevert();
        token.setAuthority(nullAuthority, "");
        vm.stopPrank();

        token.finalizeModuleSet();
        token.setAuthority(nullAuthority, "");

        vm.startPrank(caller);
        vm.expectRevert();
        token.subMargin(underlying, 1);
        vm.expectRevert();
        token.setWeth(caller);
        vm.stopPrank();
    }

    function test_fullHandoffFromUnrelatedAccounts() public {
        // Bootstrap: authority configures margins, positions, and the bridge module.
        MintBurnModule bridge = new MintBurnModule();
        token.registerPositionModule(underlying, position);
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
        token.addMargin(underlying, 3);
        underlying.mint(address(token), 10 ether);
        underlying.mint(ALICE, 10 ether);

        // Handoff: finalize the set, then renounce to the null authority.
        token.finalizeModuleSet();
        token.setAuthority(nullAuthority, "");
        assertEq(address(token.authority()), address(nullAuthority));

        // Unrelated accounts run the permissionless mode.
        vm.startPrank(ALICE);
        underlying.approve(address(token), 1 ether);
        uint256 minted = token.deposit(underlying, 1 ether, ALICE, ALICE);
        token.withdraw(underlying, minted / 2, ALICE);
        vm.stopPrank();

        vm.prank(address(bridge));
        token.moduleMint(ALICE, 1 ether);
        vm.prank(address(position));
        token.allocate(underlying, 1 ether);
    }

    /// @notice A core can be constructed directly onto a richer authority: the role
    ///         authority learns its admin and operator set from constructor bootstrap data.
    function test_constructorBootstrapsRoleAuthority() public {
        RoleAuthority roles = new RoleAuthority();
        address[] memory ops = new address[](1);
        ops[0] = ALICE;
        ModularTokenCore roleToken = new ModularTokenCore(
            address(0),
            abi.encode(roles, abi.encode(address(this), ops), address(this), "RoleToken", "ROLE", address(0))
        );
        assertEq(roles.adminOf(address(roleToken)), address(this));
        assertTrue(roles.isOperator(address(roleToken), ALICE));
        // The operator is authorized immediately: the deployment started advanced.
        vm.prank(ALICE);
        roleToken.addMargin(underlying, 3);
        assertEq(roleToken.margin(underlying), 3);
        // Strangers remain unauthorized.
        vm.prank(MULTISIG);
        vm.expectRevert();
        roleToken.addMargin(underlying, 3);
        // Admin manages the operator set.
        roles.setOperator(address(roleToken), MULTISIG, true);
        vm.prank(MULTISIG);
        roleToken.addMargin(underlying, 1);
        assertEq(roleToken.margin(underlying), 4);
    }

    function test_roleAuthorityClaimRejectsReclaimAndZeroAdmin() public {
        RoleAuthority roles = new RoleAuthority();
        vm.expectRevert(RoleAuthority.InvalidAdmin.selector);
        roles.claim(abi.encode(address(0), new address[](0)));
        address[] memory ops = new address[](0);
        roles.claim(abi.encode(ALICE, ops));
        vm.expectRevert(abi.encodeWithSelector(RoleAuthority.CoreAlreadyClaimed.selector, address(this)));
        roles.claim(abi.encode(address(this), ops));
    }

    /// @notice Default deployments prime no WETH (byte-identical per chain); the
    ///         authority can enable ETH wrapping later, exactly once.
    function test_setWethEnablesEthWrappingOnce() public {
        MockWETH weth = new MockWETH();
        // token was deployed with weth = address(0) (see setUp).
        vm.expectRevert(ModularTokenCore.WethNotConfigured.selector);
        token.depositEth{value: 1 ether}(ALICE);

        token.setWeth(address(weth));
        assertEq(token.weth(), address(weth));

        vm.expectRevert(ModularTokenCore.WethAlreadySet.selector);
        token.setWeth(address(weth));

        // Strangers cannot set it.
        ModularTokenCore bare = new ModularTokenCore(
            address(0), abi.encode(authority, abi.encode(address(this)), address(this), "B", "B", address(0))
        );
        vm.prank(ALICE);
        vm.expectRevert();
        bare.setWeth(address(weth));
    }

    /// @notice RoleAuthority is its own fee recipient and splits payouts across the
    ///         configured recipients pro-rata by basis points.
    function test_roleAuthoritySplitsFees() public {
        RoleAuthority roles = new RoleAuthority();
        address[] memory ops = new address[](0);
        ModularTokenCore roleToken = new ModularTokenCore(
            address(0),
            abi.encode(roles, abi.encode(address(this), ops), address(this), "RoleToken", "ROLE", address(0))
        );
        roleToken.addMargin(underlying, 3);

        address[] memory recipients = new address[](2);
        recipients[0] = ALICE;
        recipients[1] = MULTISIG;
        uint256[] memory shares = new uint256[](2);
        shares[0] = 7_000;
        shares[1] = 3_000;
        roles.setFeeSplit(address(roleToken), recipients, shares);

        // Generate fee revenue: fees accumulate at the authority.
        underlying.mint(address(roleToken), 10 ether);
        underlying.mint(ALICE, 1 ether);
        vm.startPrank(ALICE);
        underlying.approve(address(roleToken), 1 ether);
        roleToken.deposit(underlying, 1 ether, ALICE, ALICE);
        vm.stopPrank();
        uint256 fees = roleToken.balanceOf(address(roles));
        assertGt(fees, 0);

        uint256 aliceBefore = roleToken.balanceOf(ALICE);
        roles.distribute(address(roleToken), roleToken);
        assertEq(roleToken.balanceOf(ALICE), aliceBefore + fees * 7_000 / 10_000);
        assertEq(roleToken.balanceOf(MULTISIG), fees - fees * 7_000 / 10_000, "last recipient takes the remainder");
        assertEq(roleToken.balanceOf(address(roles)), 0);
    }
}
