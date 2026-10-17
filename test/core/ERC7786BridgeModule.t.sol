// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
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
        token = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Token", "TKN", address(0))
        );
        bridge = new ERC7786BridgeModule(address(this), new CrosschainLinked.Link[](0));
        gateway = new MockGateway();
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
        bridge.addChain(address(gateway), REMOTE_CHAIN_ID);
    }

    function remoteRecipient() internal view returns (bytes memory) {
        return InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE);
    }

    function receivePayload(address from, address to, uint256 amount, address core)
        internal
        view
        returns (bytes memory)
    {
        return abi.encode(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, from), abi.encodePacked(to), amount, core);
    }

    function test_sendBurnsAndRoutesThroughGateway() public {
        uint256 supplyBefore = token.totalSupply();
        bytes32 sendId = bridge.crosschainTransfer(address(token), remoteRecipient(), 1 ether);

        assertTrue(sendId != bytes32(0));
        assertEq(token.totalSupply(), supplyBefore - 1 ether);
        assertEq(token.balanceOf(address(this)), supplyBefore - 1 ether);
        assertEq(token.moduleMintOutstanding(), 0);
    }

    function test_transferFromSpendsAllowance() public {
        token.approve(address(bridge), 1 ether);
        uint256 supplyBefore = token.totalSupply();

        bridge.crosschainTransferFrom(address(token), address(this), remoteRecipient(), 1 ether);

        assertEq(token.totalSupply(), supplyBefore - 1 ether);
        assertEq(token.allowance(address(this), address(bridge)), 0);
    }

    function test_transferFromWithoutAllowanceReverts() public {
        vm.expectRevert();
        bridge.crosschainTransferFrom(address(token), address(this), remoteRecipient(), 1 ether);
    }

    function test_receiveMintsThroughAuthorizedGateway() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload = receivePayload(ALICE, ALICE, 1 ether, address(token));
        uint256 supplyBefore = token.totalSupply();

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, payload);

        assertEq(token.totalSupply(), supplyBefore + 1 ether);
        assertEq(token.balanceOf(ALICE), 1 ether);
        assertEq(token.moduleMintOutstanding(), 1 ether);
    }

    function test_receiveRejectsWrongGateway() public {
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        vm.expectRevert();
        bridge.receiveMessage(keccak256("message-1"), sender, receivePayload(ALICE, ALICE, 1 ether, address(token)));
    }

    function test_receiveRejectsWrongCounterpart() public {
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, ALICE);
        vm.prank(address(gateway));
        vm.expectRevert();
        bridge.receiveMessage(keccak256("message-1"), sender, receivePayload(ALICE, ALICE, 1 ether, address(token)));
    }

    function test_receiveReplayReverts() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        bytes memory payload = receivePayload(ALICE, ALICE, 1 ether, address(token));

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, payload);
        vm.prank(address(gateway));
        vm.expectRevert();
        bridge.receiveMessage(receiveId, sender, payload);
    }

    function test_oneBridgeServesManyCores() public {
        ModularTokenCore other = new ModularTokenCore(
            address(0), abi.encode(new OwnedAuthority(), abi.encode(ALICE), ALICE, "Other", "OTHR", address(0))
        );
        vm.prank(ALICE);
        other.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);

        // The second core receives through the same bridge; only its own supply moves.
        bytes32 receiveId = keccak256("message-other");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));
        uint256 tokenSupplyBefore = token.totalSupply();
        uint256 otherSupplyBefore = other.totalSupply();

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, receivePayload(ALICE, ALICE, 0.5 ether, address(other)));

        assertEq(other.balanceOf(ALICE), otherSupplyBefore + 0.5 ether);
        assertEq(token.totalSupply(), tokenSupplyBefore);

        // An unregistered core rejects the bridge's mint.
        ModularTokenCore stranger = new ModularTokenCore(
            address(0), abi.encode(new OwnedAuthority(), abi.encode(ALICE), ALICE, "Stranger", "STGR", address(0))
        );
        vm.prank(address(gateway));
        vm.expectRevert();
        bridge.receiveMessage(
            keccak256("message-stranger"), sender, receivePayload(ALICE, ALICE, 1 ether, address(stranger))
        );
    }

    function test_mintBurnNetCapacityAllowsRepeatedFlow() public {
        bytes32 receiveId = keccak256("message-1");
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(bridge));

        vm.prank(address(gateway));
        bridge.receiveMessage(receiveId, sender, receivePayload(ALICE, ALICE, 0.5 ether, address(token)));
        assertEq(token.moduleMintOutstanding(), 0.5 ether);

        // Bridge back out: burning releases the mint capacity.
        token.transfer(ALICE, 0.5 ether);
        vm.prank(ALICE);
        bridge.crosschainTransfer(address(token), remoteRecipient(), 0.5 ether);
        assertEq(token.moduleMintOutstanding(), 0);
    }

    function test_addChainRequiresOperator() public {
        vm.prank(ALICE);
        vm.expectRevert();
        bridge.addChain(address(gateway), 3);
    }

    function test_unregisteredBridgeCannotMint() public {
        ModularTokenCore bare = new ModularTokenCore(
            address(0), abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "X", "X", address(0))
        );
        ERC7786BridgeModule orphan = new ERC7786BridgeModule(address(this), new CrosschainLinked.Link[](0));
        MockGateway orphanGateway = new MockGateway();
        orphan.addChain(address(orphanGateway), REMOTE_CHAIN_ID);

        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(orphan));
        vm.prank(address(orphanGateway));
        vm.expectRevert();
        orphan.receiveMessage(keccak256("x"), sender, receivePayload(ALICE, ALICE, 1 ether, address(bare)));
    }
}
