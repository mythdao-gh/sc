// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Strings} from "openzeppelin-contracts/contracts/utils/Strings.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {AxelarGatewayAdapter} from "@openzeppelin/community-contracts/crosschain/axelar/AxelarGatewayAdapter.sol";
import {IAxelarGateway} from "@axelar-network/axelar-gmp-sdk-solidity/contracts/interfaces/IAxelarGateway.sol";
import {Token} from "../src/Token.sol";

/// @notice Fork test: runs crosschainTransfer on a mainnet fork and verifies the message
/// reaches the real Axelar gateway contract with the right destination. Delivery on the
/// destination chain (Axelar consensus + execution) cannot be simulated on a fork.
contract TokenAxelarForkTest is Test {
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

    function test_fork_crosschainTransferRoutesThroughAxelarGateway() public {
        AxelarGatewayAdapter adapter = new AxelarGatewayAdapter(IAxelarGateway(AXELAR_GATEWAY_MAINNET), address(this));
        Token token = new Token(address(0), abi.encode(address(this), "Token", "TKN", address(0)));

        adapter.registerChainEquivalence(InteroperableAddress.formatEvmV1(10), "optimism");
        adapter.registerRemoteGateway(InteroperableAddress.formatEvmV1(10, REMOTE_ADAPTER));
        token.addChain(address(adapter), 10);

        bytes memory to = InteroperableAddress.formatEvmV1(10, RECIPIENT);
        uint256 amount = 1 ether;
        uint256 supplyBefore = token.totalSupply();

        vm.recordLogs();
        token.crosschainTransfer(to, amount);

        // The token burned the bridged amount on the source chain.
        assertEq(token.totalSupply(), supplyBefore - amount);

        // The message reached the real Axelar gateway addressed to the remote adapter on Optimism.
        bool found;
        Vm.Log[] memory entries = vm.getRecordedLogs();
        for (uint256 i; i < entries.length; ++i) {
            Vm.Log memory entry = entries[i];
            if (entry.emitter != AXELAR_GATEWAY_MAINNET) continue;
            if (entry.topics[0] != ContractCall.selector) continue;
            found = true;

            assertEq(entry.topics[1], bytes32(uint256(uint160(address(adapter)))));
            (string memory destinationChain, string memory destinationContractAddress, bytes memory payload) =
                abi.decode(entry.data, (string, string, bytes));
            assertEq(destinationChain, "optimism");
            assertEq(destinationContractAddress, Strings.toChecksumHexString(REMOTE_ADAPTER));

            // The ERC-7786 message goes to the counterpart token; the end recipient
            // travels inside the BridgeFungible payload.
            (bytes memory sender, bytes memory recipient, bytes memory inner) =
                abi.decode(payload, (bytes, bytes, bytes));
            assertEq(sender, InteroperableAddress.formatEvmV1(1, address(token)));
            assertEq(recipient, InteroperableAddress.formatEvmV1(10, address(token)));
            (, bytes memory innerTo, uint256 innerAmount) = abi.decode(inner, (bytes, bytes, uint256));
            assertEq(innerTo, abi.encodePacked(RECIPIENT));
            assertEq(innerAmount, amount);
        }
        assertTrue(found, "Axelar ContractCall not emitted");
    }
}
