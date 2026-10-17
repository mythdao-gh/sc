// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "openzeppelin-contracts/contracts/interfaces/IERC4626.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {ERC4626PositionModule} from "../../src/modules/ERC4626PositionModule.sol";
import {OwnedAuthority} from "../../src/modules/OwnedAuthority.sol";
import {MockERC4626Vault} from "../mocks/MockERC4626Vault.sol";
import {MockUnderlying} from "../mocks/MockUnderlying.sol";

contract ERC4626PositionModuleTest is Test {
    address internal constant ALICE = address(0xA11CE);

    ModularTokenCore internal token;
    MockUnderlying internal underlying;
    MockERC4626Vault internal vault;
    ERC4626PositionModule internal position;

    function setUp() public {
        token = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Token", "TKN", address(0))
        );
        underlying = new MockUnderlying();
        vault = new MockERC4626Vault(underlying);
        // Per-asset shared module: asset + vault are immutable at construction.
        position = new ERC4626PositionModule(underlying, vault);
        token.registerPositionModule(underlying, position);
        token.addMargin(underlying, 3);
    }

    function test_constructorRejectsZeroAddresses() public {
        vm.expectRevert(ERC4626PositionModule.InvalidAddress.selector);
        new ERC4626PositionModule(IERC20(address(0)), vault);
        vm.expectRevert(ERC4626PositionModule.InvalidAddress.selector);
        new ERC4626PositionModule(underlying, IERC4626(address(0)));
    }

    function test_constructorRejectsVaultAssetMismatch() public {
        MockERC4626Vault otherVault = new MockERC4626Vault(new MockUnderlying());
        vm.expectRevert();
        new ERC4626PositionModule(underlying, otherVault);
    }

    function test_registerRejectsAssetMismatch() public {
        MockUnderlying other = new MockUnderlying();
        vm.expectRevert();
        token.registerPositionModule(other, position);
    }

    function test_foreignAssetCallsRevert() public {
        MockUnderlying other = new MockUnderlying();
        vm.expectRevert();
        position.totalAssets(address(token), other);
    }

    function test_allocateDepositsIntoVault() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 4 ether);

        assertEq(underlying.balanceOf(address(token)), 6 ether);
        assertEq(position.totalAssets(address(token), underlying), 4 ether);
        assertEq(token.managedAssets(underlying), 10 ether);
    }

    function test_oneModuleVaultsManyCores() public {
        ModularTokenCore other = new ModularTokenCore(
            address(0), abi.encode(new OwnedAuthority(), abi.encode(ALICE), ALICE, "Other", "OTHR", address(0))
        );
        vm.prank(ALICE);
        other.registerPositionModule(underlying, position);

        underlying.mint(address(token), 10 ether);
        underlying.mint(address(other), 20 ether);
        token.allocate(underlying, 4 ether);
        vm.prank(ALICE);
        other.allocate(underlying, 8 ether);

        assertEq(position.totalAssets(address(token), underlying), 4 ether);
        assertEq(position.totalAssets(address(other), underlying), 8 ether);
        // Tenants cannot touch each other's value: the second core tracks 8 ether of
        // shares, so withdrawing more reverts on its own accounting, not the pool's.
        vm.prank(address(other));
        vm.expectRevert();
        position.withdraw(underlying, 8.5 ether, ALICE);
    }

    function test_depositAboveVaultCapReverts() public {
        underlying.mint(address(token), 10 ether);
        vault.setDepositCap(2 ether);
        vm.expectRevert();
        token.allocate(underlying, 4 ether);
    }

    function test_yieldRaisesManagedAssetsAndWithdrawalValue() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 10 ether);
        vault.accrue(10 ether);

        // EIP-4626 inflation-protection offsets leave the redeemable value 1 wei short.
        uint256 positionAssets = 20 ether - 1;
        assertEq(position.totalAssets(address(token), underlying), positionAssets);
        assertEq(token.managedAssets(underlying), positionAssets);

        uint256 expected = (0.1 ether * positionAssets) / token.totalSupply();
        uint256 received = token.withdraw(underlying, 0.1 ether, ALICE);
        assertEq(received, expected);
        assertEq(underlying.balanceOf(ALICE), expected);
    }

    function test_shareFeeWithdrawPaysExactAssets() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 10 ether);
        vault.setWithdrawFeeBps(100); // 1% share fee

        uint256 expected = (0.1 ether * 10 ether) / token.totalSupply();
        uint256 sharesBefore = vault.balanceOf(address(position));
        uint256 received = token.withdraw(underlying, 0.1 ether, ALICE);

        assertEq(received, expected);
        assertEq(underlying.balanceOf(ALICE), expected);
        // Fee is charged in shares: more shares burned than the raw rate implies.
        uint256 rawShares = vault.convertToShares(expected);
        assertGt(sharesBefore - vault.balanceOf(address(position)), rawShares);
    }

    function test_withdrawAboveLiquidityLimitReverts() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 10 ether);
        vault.setLiquidityLimit(0.05 ether);

        vm.expectRevert();
        token.withdraw(underlying, 0.1 ether, ALICE);
    }

    function test_asyncWithdrawRevertsAtomically() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 10 ether);
        vault.setAsyncMode(true);

        uint256 sharesBefore = vault.balanceOf(address(position));
        uint256 supplyBefore = token.totalSupply();
        vm.expectRevert();
        token.withdraw(underlying, 0.1 ether, ALICE);
        assertEq(vault.balanceOf(address(position)), sharesBefore);
        assertEq(token.totalSupply(), supplyBefore);
        assertEq(underlying.balanceOf(ALICE), 0);
    }

    function test_vaultLossDropsManagedAssets() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 10 ether);
        vault.lose(4 ether);

        assertEq(position.totalAssets(address(token), underlying), 6 ether);
        assertEq(token.managedAssets(underlying), 6 ether);
    }

    function test_zeroDepositReverts() public {
        underlying.mint(address(token), 10 ether);
        vm.expectRevert();
        token.allocate(underlying, 0);
    }

    function testFuzz_vaultRoundTripCreatesNoValue(uint256 reserve, uint256 allocation, uint256 shares) public {
        reserve = bound(reserve, 1 ether, 1_000 ether);
        allocation = bound(allocation, 1, reserve);
        shares = bound(shares, 1, token.totalSupply() / 2);

        underlying.mint(address(token), reserve);
        token.allocate(underlying, allocation);
        uint256 managedBefore = token.managedAssets(underlying);
        uint256 supplyBefore = token.totalSupply();

        uint256 received = token.withdraw(underlying, shares, ALICE);

        // Burning shares removes exactly the paid-out value from the system.
        assertEq(received, (shares * managedBefore) / supplyBefore);
        assertLe(token.managedAssets(underlying), managedBefore - received + 1);
        assertEq(token.totalSupply(), supplyBefore - shares);
    }
}
