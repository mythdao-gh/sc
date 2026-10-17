// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Strings} from "openzeppelin-contracts/contracts/utils/Strings.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {AxelarGatewayAdapter} from "@openzeppelin/community-contracts/crosschain/axelar/AxelarGatewayAdapter.sol";
import {IAxelarGateway} from "@axelar-network/axelar-gmp-sdk-solidity/contracts/interfaces/IAxelarGateway.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";
import {ERC7786BridgeModule} from "../src/modules/ERC7786BridgeModule.sol";
import {OwnedAuthority} from "../src/modules/OwnedAuthority.sol";
import {ModuleCapabilities} from "../src/interfaces/IModule.sol";

/// @notice Fork test: the bridge module's crosschainTransfer must reach the real Axelar
/// gateway with the same message semantics the monolith produced — same outer payload
/// shape, same inner BridgeFungible encoding — with the bridge module as counterpart.
/// Delivery on the destination chain cannot be simulated on a fork.
contract ERC7786BridgeAxelarForkTest is Test {
    // https://github.com/axelarnetwork/axelar-contract-deployments (mainnet.json)
    address internal constant AXELAR_GATEWAY_MAINNET = 0x4F4495243837681061C4743b74B3eEdf548D56A5;
    address internal constant REMOTE_ADAPTER = address(0xAD9A7E8);
    address internal constant RECIPIENT = address(0xA11CE);

    event ContractCall(
        address indexed sender,
        string destinationChain,
        string destinationContractAddress,
        bytes32 indexed payloadHash,
        bytes payload
    );

    function setUp() public {
        vm.createSelectFork("mainnet");
    }

    function test_fork_bridgeModuleRoutesThroughAxelarGateway() public {
        AxelarGatewayAdapter adapter = new AxelarGatewayAdapter(IAxelarGateway(AXELAR_GATEWAY_MAINNET), address(this));
        ModularTokenCore token = new ModularTokenCore(
            address(0),
            abi.encode(new OwnedAuthority(), abi.encode(address(this)), address(this), "Token", "TKN", address(0))
        );
        ERC7786BridgeModule bridge = new ERC7786BridgeModule(address(this), new CrosschainLinked.Link[](0));
        token.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);

        adapter.registerChainEquivalence(InteroperableAddress.formatEvmV1(10), "optimism");
        adapter.registerRemoteGateway(InteroperableAddress.formatEvmV1(10, REMOTE_ADAPTER));
        bridge.addChain(address(adapter), 10);

        bytes memory to = InteroperableAddress.formatEvmV1(10, RECIPIENT);
        uint256 amount = 1 ether;
        uint256 supplyBefore = token.totalSupply();

        vm.recordLogs();
        bridge.crosschainTransfer(address(token), to, amount);

        // The core burned the bridged amount on the source chain.
        assertEq(token.totalSupply(), supplyBefore - amount);

        bool found;
        Vm.Log[] memory entries = vm.getRecordedLogs();
        for (uint256 i; i < entries.length; ++i) {
            Vm.Log memory entry = entries[i];
            if (entry.emitter != AXELAR_GATEWAY_MAINNET) continue;
            if (entry.topics[0] != ContractCall.selector) continue;
            found = true;

            // The Axelar-visible sender is the adapter, exactly as in the monolith flow;
            // the bridge module appears as the ERC-7786 counterpart inside the payload.
            assertEq(entry.topics[1], bytes32(uint256(uint160(address(adapter)))));
            (string memory destinationChain, string memory destinationContractAddress, bytes memory payload) =
                abi.decode(entry.data, (string, string, bytes));
            assertEq(destinationChain, "optimism");
            assertEq(destinationContractAddress, Strings.toChecksumHexString(REMOTE_ADAPTER));

            // The ERC-7786 message goes from the local bridge module to its remote
            // counterpart (was the monolith token); the end recipient and the tenant
            // core travel inside the extended BridgeFungible payload.
            (bytes memory sender, bytes memory recipient, bytes memory inner) =
                abi.decode(payload, (bytes, bytes, bytes));
            assertEq(sender, InteroperableAddress.formatEvmV1(1, address(bridge)));
            assertEq(recipient, InteroperableAddress.formatEvmV1(10, address(bridge)));
            (, bytes memory innerTo, uint256 innerAmount, address innerCore) =
                abi.decode(inner, (bytes, bytes, uint256, address));
            assertEq(innerTo, abi.encodePacked(RECIPIENT));
            assertEq(innerAmount, amount);
            assertEq(innerCore, address(token));
        }
        assertTrue(found, "Axelar ContractCall not emitted");
    }
}
