// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {DeployModularScript} from "../script/DeployModular.s.sol";

interface ICreateXDeploy {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
}

/// @notice Fork test: every modular contract deploys through the real CreateX at the
/// address the script predicts, so the topology is deterministic across chains.
contract DeployModularForkTest is Test, DeployModularScript {
    address internal constant DEPLOYER = address(0xDEADBEEF);

    function setUp() public {
        vm.createSelectFork("mainnet");
    }

    function assertPredictedDeployment(bytes32 salt, bytes memory initCode) internal returns (address predicted) {
        predicted = create2Address(salt, initCode);
        vm.prank(DEPLOYER);
        address deployed = ICreateXDeploy(address(CREATEX)).deployCreate2(salt, initCode);
        assertEq(deployed, predicted, "CreateX address mismatch");
        assertGt(deployed.code.length, 0, "no code deployed");
    }

    function test_fork_modularTopologyAddressesAreDeterministic() public {
        address authority = assertPredictedDeployment(AUTHORITY_SALT, authorityInitCode(DEPLOYER));
        assertPredictedDeployment(NULL_AUTHORITY_SALT, nullAuthorityInitCode());
        address core = assertPredictedDeployment(CORE_SALT, coreInitCode(authority, DEPLOYER, "GoatCoin", "GOAT"));
        assertPredictedDeployment(BRIDGE_SALT, bridgeInitCode(core));
        assertPredictedDeployment(ADAPTER_SALT, adapterInitCode(currentChain().axelarGateway, DEPLOYER));

        // The deployed core is wired to the deployed authority and holder.
        ModularTokenCoreView coreView = ModularTokenCoreView(core);
        assertEq(address(coreView.authority()), authority);
        assertEq(coreView.balanceOf(DEPLOYER), coreView.totalSupply());
        assertEq(coreView.name(), "GoatCoin");
    }

    /// @notice A second deployer can reuse the canonical Axelar adapter: the override
    /// deploys only authority + core + bridge and never touches adapter registration.
    function test_fork_sharedAdapterReuse() public {
        address second = address(0xCAFE);
        vm.deal(DEPLOYER, 100 ether);
        vm.deal(second, 100 ether);
        vm.setEnv("FINALIZE", "false");
        vm.setEnv("RENOUNCE", "false");

        vm.setEnv("DEPLOYER", vm.toString(DEPLOYER));
        run();
        address canonicalAdapter = adapterAddressFor(currentChain(), DEPLOYER);
        assertGt(canonicalAdapter.code.length, 0, "canonical adapter not deployed");

        vm.setEnv("DEPLOYER", vm.toString(second));
        vm.setEnv("TOKEN_NAME", "CopyCoin");
        vm.setEnv("TOKEN_SYMBOL", "COPY");
        vm.setEnv("ADAPTER_ADDRESS", vm.toString(canonicalAdapter));
        run();

        // The second deployer's authority, core, and bridge exist; no second adapter.
        address authorityB = create2Address(AUTHORITY_SALT, authorityInitCode(second));
        address coreB = create2Address(CORE_SALT, coreInitCode(authorityB, second, "CopyCoin", "COPY"));
        address bridgeB = create2Address(BRIDGE_SALT, bridgeInitCode(coreB));
        assertGt(authorityB.code.length, 0);
        assertGt(coreB.code.length, 0);
        assertGt(bridgeB.code.length, 0);
        address adapterB = adapterAddressFor(currentChain(), second);
        assertEq(adapterB.code.length, 0, "override must not deploy a second adapter");

        // The new bridge links to the shared canonical adapter for remote chains.
        (address gateway,) = BridgeView(bridgeB).getLink(InteroperableAddress.formatEvmV1(10));
        assertEq(gateway, canonicalAdapter);
    }
}

interface BridgeView {
    function getLink(bytes memory chain) external view returns (address gateway, bytes memory counterpart);
}

interface ModularTokenCoreView {
    function authority() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function name() external view returns (string memory);
}
