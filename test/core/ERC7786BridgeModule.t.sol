// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {IAuthorityModule} from "../../src/interfaces/IAuthorityModule.sol";
import {ModularTokenCore} from "../../src/core/ModularTokenCore.sol";
import {ERC7786BridgeModule} from "../../src/modules/ERC7786BridgeModule.sol";
import {OwnedAuthority} from "../../src/modules/OwnedAuthority.sol";
import {NullAuthority} from "../../src/modules/NullAuthority.sol";
import {ModuleCapabilities} from "../../src/interfaces/IModule.sol";
import {MockGateway} from "../mocks/MockGateway.sol";

contract ERC7786BridgeModuleTest is Test {
    address internal constant ALICE = address(0xA11CE);
    uint256 internal constant REMOTE_CHAIN_ID = 2;

    ModularTokenCore internal token;
    ERC7786BridgeModule internal bridge;
    MockGateway internal gateway;

    function setUp() public {
        token = new ModularTokenCore(new OwnedAuthority(address(this)), address(this), "GoatCoin", "GOAT");
        bridge = new ERC7786BridgeModule(token);
        gateway = new MockGateway();
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
        bridge.addChain(address(gateway), REMOTE_CHAIN_ID);
    }

    function remoteRecipient() internal view returns (bytes memory) {
        return InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE);
    }

    function test_sendBurnsAndRoutesThroughGateway() public {
        uint256 supplyBefore = token.totalSupply();
        bytes32 sendId = bridge.crosschainTransfer(remoteRecipient(), 1 ether);

        assertTrue(sendId != bytes32(0));
        assertEq(token.totalSupply(), supplyBefore - 1 ether);
        assertEq(token.balanceOf(address(this)), supplyBefore - 1 ether);
        assertEq(token.moduleMintOutstanding(), 0);
    }

    function test_transferFromSpendsAllowance() public {
        token.approve(address(bridge), 1 ether);
        uint256 supplyBefore = token.totalSupply();

        bridge.crosschainTransferFrom(address(this), remoteRecipient(), 1 ether);

        assertEq(token.totalSupply(), supplyBefore - 1 ether);
        assertEq(token.allowance(address(this), address(bridge)), 0);
    }

    function test_transferFromWithoutAllowanceReverts() public {
        vm.expectRevert();
        bridge.crosschainTransferFrom(address(this), remoteRecipient(), 1 ether);
    }

    function test_receiveMintsThroughAuthorizedGateway() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE), abi.encodePacked(ALICE), 1 ether);
        uint256 supplyBefore = token.totalSupply();

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, payload);

        assertEq(token.totalSupply(), supplyBefore + 1 ether);
        assertEq(token.balanceOf(ALICE), 1 ether);
        assertEq(token.moduleMintOutstanding(), 1 ether);
    }

    function test_receiveRejectsWrongGateway() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE), abi.encodePacked(ALICE), 1 ether);

        vm.expectRevert();
        bridge.receiveMessage(receiveId, sender, payload);
    }

    function test_receiveRejectsWrongCounterpart() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE);
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE), abi.encodePacked(ALICE), 1 ether);

        vm.prank(address(gateway));
        vm.expectRevert();
        bridge.receiveMessage(receiveId, sender, payload);
    }

    function test_receiveReplayReverts() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE), abi.encodePacked(ALICE), 1 ether);

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, payload);
        vm.prank(address(gateway));
        vm.expectRevert();
        bridge.receiveMessage(receiveId, sender, payload);
    }

    function test_mintBurnNetCapacityAllowsRepeatedFlow() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE), abi.encodePacked(ALICE), 0.5 ether);

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, payload);
        assertEq(token.moduleMintOutstanding(), 0.5 ether);

        // Bridge back out: burning releases the mint capacity.
        token.transfer(ALICE, 0.5 ether);
        vm.prank(ALICE);
        bridge.crosschainTransfer(remoteRecipient(), 0.5 ether);
        assertEq(token.moduleMintOutstanding(), 0);
    }

    function test_addChainRequiresAuthority() public {
        vm.prank(ALICE);
        vm.expectRevert();
        bridge.addChain(address(gateway), 3);
    }

    function test_addChainDiesWithRenunciation() public {
        token.setAuthority(IAuthorityModule(address(new NullAuthority())));
        vm.expectRevert();
        bridge.addChain(address(gateway), 3);
    }

    function test_unregisteredBridgeCannotMint() public {
        ModularTokenCore bare = new ModularTokenCore(new OwnedAuthority(address(this)), address(this), "X", "X");
        ERC7786BridgeModule orphan = new ERC7786BridgeModule(bare);
        MockGateway orphanGateway = new MockGateway();
        orphan.addChain(address(orphanGateway), REMOTE_CHAIN_ID);

        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(orphan));
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE), abi.encodePacked(ALICE), 1 ether);
        vm.prank(address(orphanGateway));
        vm.expectRevert();
        orphan.receiveMessage(keccak256("x"), sender, payload);
    }
}
