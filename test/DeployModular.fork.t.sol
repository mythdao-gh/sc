// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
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
}

interface ModularTokenCoreView {
    function authority() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function name() external view returns (string memory);
}
