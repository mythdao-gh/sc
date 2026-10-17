// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {OwnedAuthority} from "../../src/modules/OwnedAuthority.sol";
import {MockPositionModule} from "../../src/modules/MockPositionModule.sol";
import {ERC7786BridgeModule} from "../../src/modules/ERC7786BridgeModule.sol";
import {ModuleCapabilities} from "../../src/interfaces/IModule.sol";
import {MockGateway} from "../mocks/MockGateway.sol";
import {MockUnderlying} from "../mocks/MockUnderlying.sol";

contract ModularTokenInvariantHandler is Test {
    uint256 internal constant ACTOR_COUNT = 3;
    uint256 internal constant MIN_DEPOSIT = 1_000_000;

    uint256 public constant REMOTE_CHAIN_ID = 2;

    ModularTokenCore public immutable token;
    MockUnderlying public immutable underlying;
    MockPositionModule public immutable position;
    ERC7786BridgeModule public immutable bridge;
    MockGateway public immutable gateway;
    address[ACTOR_COUNT] public actors;
    uint256 public calls;

    constructor(
        ModularTokenCore token_,
        MockUnderlying underlying_,
        MockPositionModule position_,
        ERC7786BridgeModule bridge_,
        MockGateway gateway_
    ) {
        token = token_;
        underlying = underlying_;
        position = position_;
        bridge = bridge_;
        gateway = gateway_;
        actors[0] = address(0xA11CE);
        actors[1] = address(0xB0B);
        actors[2] = address(0xCA01);
    }

    function actor(uint256 seed) internal view returns (address) {
        return actors[seed % ACTOR_COUNT];
    }

    function actTransfer(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 balance = token.balanceOf(from);
        if (balance == 0) return;
        uint256 amount = bound(rawAmount, 0, balance);
        vm.prank(from);
        token.transfer(to, amount);
        ++calls;
    }

    function actDeposit(uint256 sourceSeed, uint256 targetSeed, uint256 rawAmount) external {
        address source = actor(sourceSeed);
        address target = actor(targetSeed);
        uint256 maximum = underlying.balanceOf(source);
        if (maximum < MIN_DEPOSIT) return;
        uint256 amount = bound(rawAmount, MIN_DEPOSIT, maximum);
        vm.prank(source);
        underlying.approve(address(token), amount);
        vm.prank(source);
        try token.deposit(underlying, amount, target, source) returns (uint256) {
            ++calls;
        } catch {}
    }

    function actWithdraw(uint256 actorSeed, uint256 targetSeed, uint256 rawAmount) external {
        address source = actor(actorSeed);
        address target = actor(targetSeed);
        uint256 balance = token.balanceOf(source);
        if (balance == 0) return;
        uint256 amount = bound(rawAmount, 1, balance);
        vm.prank(source);
        try token.withdraw(underlying, amount, target) returns (uint256) {
            ++calls;
        } catch {}
    }

    function actAllocate(uint256 rawAmount) external {
        uint256 idle = underlying.balanceOf(address(token));
        if (idle == 0) return;
        uint256 amount = bound(rawAmount, 1, idle);
        vm.prank(address(position));
        try token.allocate(underlying, amount) returns (uint256) {
            ++calls;
        } catch {}
    }

    function actSetYield(uint256 rawAmount) external {
        // Yield is minted as new underlying held by the module, shared pro-rata.
        uint256 amount = bound(rawAmount, 0, 100 ether);
        position.setYield(amount);
        ++calls;
    }

    function actSetLoss(uint256 rawAmount) external {
        // Loss destroys underlying held by the module, shared pro-rata; never let the
        // pool hit zero while shares exist (the mock's share math divides by it).
        uint256 pool = position.totalManaged();
        if (pool == 0) return;
        uint256 amount = bound(rawAmount, 0, pool - 1);
        try position.setLoss(amount) {
            ++calls;
        } catch {}
    }

    function actBridgeSend(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 balance = token.balanceOf(from);
        if (balance == 0) return;
        uint256 amount = bound(rawAmount, 1, balance);
        vm.prank(from);
        try bridge.crosschainTransfer(
            address(token), InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, to), amount
        ) returns (
            bytes32
        ) {
            ++calls;
        } catch {}
    }

    function actBridgeReceive(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 amount = bound(rawAmount, 1, 10 ether);
        bytes32 receiveId = keccak256(abi.encode("bridge", calls, fromSeed, amount));
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload = abi.encode(
            InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, from), abi.encodePacked(to), amount, address(token)
        );

        vm.prank(address(gateway));
        try bridge.receiveMessage(receiveId, sender, payload) returns (bytes4) {
            ++calls;
        } catch {}
    }
}

contract ModularTokenCoreInvariantTest is Test {
    ModularTokenCore internal token;
    OwnedAuthority internal authority;
    MockUnderlying internal underlying;
    MockPositionModule internal position;
    ERC7786BridgeModule internal bridge;
    MockGateway internal gateway;
    ModularTokenInvariantHandler internal handler;

    function setUp() public {
        authority = new OwnedAuthority();
        token = new ModularTokenCore(
            address(0), abi.encode(authority, abi.encode(address(this)), address(this), "Token", "TKN", address(0))
        );
        underlying = new MockUnderlying();
        position = new MockPositionModule(underlying);
        token.registerPositionModule(underlying, position);
        token.addMargin(underlying, 3);
        underlying.mint(address(token), 1_000 ether);
        underlying.mint(address(0xA11CE), 1_000 ether);
        underlying.mint(address(0xB0B), 1_000 ether);
        underlying.mint(address(0xCA01), 1_000 ether);

        bridge = new ERC7786BridgeModule(address(this), new CrosschainLinked.Link[](0));
        gateway = new MockGateway();
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
        bridge.addChain(address(gateway), 2);

        handler = new ModularTokenInvariantHandler(token, underlying, position, bridge, gateway);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = ModularTokenInvariantHandler.actTransfer.selector;
        selectors[1] = ModularTokenInvariantHandler.actDeposit.selector;
        selectors[2] = ModularTokenInvariantHandler.actWithdraw.selector;
        selectors[3] = ModularTokenInvariantHandler.actAllocate.selector;
        selectors[4] = ModularTokenInvariantHandler.actSetYield.selector;
        selectors[5] = ModularTokenInvariantHandler.actSetLoss.selector;
        selectors[6] = ModularTokenInvariantHandler.actBridgeSend.selector;
        selectors[7] = ModularTokenInvariantHandler.actBridgeReceive.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function invariant_totalSupplyEqualsTrackedBalances() public view {
        uint256 tracked = token.balanceOf(address(this)) + token.balanceOf(address(0xA11CE))
            + token.balanceOf(address(0xB0B)) + token.balanceOf(address(0xCA01));
        assertEq(tracked, token.totalSupply());
    }

    function invariant_managedAssetsAreCountedOnce() public view {
        assertEq(
            token.managedAssets(underlying),
            underlying.balanceOf(address(token)) + position.totalAssets(address(token), underlying)
        );
    }

    function invariant_authorityIsStable() public view {
        assertEq(address(token.authority()), address(authority));
    }
}
