// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC4626} from "openzeppelin-contracts/contracts/interfaces/IERC4626.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {OwnedAuthority} from "../../src/modules/OwnedAuthority.sol";
import {ERC4626PositionModule} from "../../src/modules/ERC4626PositionModule.sol";
import {MockERC4626Vault} from "../mocks/MockERC4626Vault.sol";
import {MockUnderlying} from "../mocks/MockUnderlying.sol";

contract ERC4626PositionModuleTest is Test {
    address internal constant ALICE = address(0xA11CE);

    ModularTokenCore internal token;
    MockUnderlying internal underlying;
    MockERC4626Vault internal vault;
    ERC4626PositionModule internal position;

    function setUp() public {
        token = new ModularTokenCore(new OwnedAuthority(address(this)), address(this), "GoatCoin", "GOAT");
        underlying = new MockUnderlying();
        vault = new MockERC4626Vault(underlying);
        position = new ERC4626PositionModule(IERC4626(address(vault)));
        token.registerPositionModule(underlying, position);
        token.addMargin(underlying, 3);
    }

    function test_constructorRejectsZeroVault() public {
        vm.expectRevert();
        new ERC4626PositionModule(IERC4626(address(0)));
    }

    function test_registerRejectsAssetMismatch() public {
        MockUnderlying other = new MockUnderlying();
        MockERC4626Vault otherVault = new MockERC4626Vault(other);
        ERC4626PositionModule otherPosition = new ERC4626PositionModule(IERC4626(address(otherVault)));
        vm.expectRevert();
        token.registerPositionModule(underlying, otherPosition);
    }

    function test_allocateDepositsIntoVault() public {
        underlying.mint(address(token), 10 ether);
        token.allocate(underlying, 4 ether);

        assertEq(underlying.balanceOf(address(token)), 6 ether);
        assertEq(vault.balanceOf(address(position)), 4 ether);
        assertEq(position.totalAssets(), 4 ether);
        assertEq(token.managedAssets(underlying), 10 ether);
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
        assertEq(position.totalAssets(), positionAssets);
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

        assertEq(position.totalAssets(), 6 ether);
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
