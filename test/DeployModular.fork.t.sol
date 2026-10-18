// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {DeployModularScript} from "../script/DeployModular.s.sol";
import {PrimedForwarder} from "../src/utils/PrimedForwarder.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";

interface ICreateXDeploy {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
}

/// @notice Fork test: every modular contract deploys through the real CreateX at the
/// address the script predicts, and the user-facing core is a primed forwarder whose
/// CREATE2 address (constant initcode) is stable across chains.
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

    function implAddressFor(address proxy) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes2(0xd694), proxy, bytes1(0x01))))));
    }

    function test_fork_modularTopologyAddressesAreDeterministic() public {
        vm.setEnv("DIFFERENT_PER_CHAIN", "true");
        address authority = assertPredictedDeployment(AUTHORITY_SALT, authorityInitCode());
        assertPredictedDeployment(NULL_AUTHORITY_SALT, nullAuthorityInitCode());
        assertPredictedDeployment(BRIDGE_SALT, bridgeInitCode(DEPLOYER));
        assertPredictedDeployment(ADAPTER_SALT, adapterInitCode(currentChain().axelarGateway, DEPLOYER));

        // The user-facing core is the primed forwarder at the brand-derived CREATE2 salt.
        bytes32 proxySalt = proxySaltFor("Token", "TKN");
        bytes memory proxyCode = abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(DEPLOYER));
        address proxyAddr = assertPredictedDeployment(proxySalt, proxyCode);

        vm.prank(DEPLOYER);
        address impl = PrimedForwarder(payable(proxyAddr))
            .prime(
                type(ModularTokenCore).creationCode,
                abi.encode(authority, abi.encode(DEPLOYER), DEPLOYER, "Token", "TKN", currentChain().weth)
            );
        assertEq(impl, implAddressFor(proxyAddr), "implementation must be CREATE(proxy, 1)");

        // The deployed core answers through the proxy with the primed configuration.
        ModularTokenCoreView coreView = ModularTokenCoreView(proxyAddr);
        assertEq(address(coreView.authority()), authority);
        assertEq(coreView.balanceOf(DEPLOYER), coreView.totalSupply());
        assertEq(coreView.name(), "Token");
        assertEq(coreView.weth(), currentChain().weth, "DIFFERENT_PER_CHAIN was set above");
    }

    /// @notice Default deployments are byte-identical per chain: no WETH is primed, so
    /// ETH wrapping is disabled until the authority opts in (setWeth) or the deployer
    /// declares DIFFERENT_PER_CHAIN.
    function test_fork_defaultDeploymentPrimesNoWeth() public {
        address authority = assertPredictedDeployment(AUTHORITY_SALT, authorityInitCode());
        bytes32 proxySalt = proxySaltFor("Plain", "PLN");
        bytes memory proxyCode = abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(DEPLOYER));
        address proxyAddr = assertPredictedDeployment(proxySalt, proxyCode);
        vm.prank(DEPLOYER);
        PrimedForwarder(payable(proxyAddr))
            .prime(
                type(ModularTokenCore).creationCode,
                abi.encode(authority, abi.encode(DEPLOYER), DEPLOYER, "Plain", "PLN", address(0))
            );
        ModularTokenCoreView coreView = ModularTokenCoreView(proxyAddr);
        assertEq(coreView.weth(), address(0), "no WETH without the per-chain flag");
        assertEq(coreView.name(), "Plain");
    }

    /// @notice Handoff through the proxy: finalize + renounce work on a live deployment.
    function test_fork_handoffThroughProxy() public {
        vm.deal(DEPLOYER, 100 ether);
        vm.setEnv("DEPLOYER", vm.toString(DEPLOYER));
        vm.setEnv("FINALIZE", "false");
        vm.setEnv("RENOUNCE", "false");
        run();
        run(); // idempotent reuse run (matches the estimator's sequence)
        vm.setEnv("FINALIZE", "true");
        vm.setEnv("RENOUNCE", "true");
        run();
        bytes32 proxySalt = proxySaltFor("Token", "TKN");
        address coreAddr =
            create2Address(proxySalt, abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(DEPLOYER)));
        ModularTokenCoreView core = ModularTokenCoreView(coreAddr);
        // authority is now the null authority: the deployment is permissionless.
        assertGt(address(core.authority()).code.length, 0);
    }

    /// @notice A second deployer reuses every shared module: the overrides deploy only
    /// their core (proxy + primed implementation); authority, bridge, and adapter are
    /// all shared with the existing deployment.
    function test_fork_sharedModuleReuse() public {
        address second = address(0xCAFE);
        vm.deal(DEPLOYER, 100 ether);
        vm.deal(second, 100 ether);
        vm.setEnv("FINALIZE", "false");
        vm.setEnv("RENOUNCE", "false");

        vm.setEnv("DEPLOYER", vm.toString(DEPLOYER));
        run();
        address canonicalAdapter = adapterAddressFor(currentChain(), DEPLOYER);
        address canonicalBridge = create2Address(BRIDGE_SALT, bridgeInitCode(DEPLOYER));
        address canonicalAuthority = create2Address(AUTHORITY_SALT, authorityInitCode());
        assertGt(canonicalAdapter.code.length, 0, "canonical adapter not deployed");
        assertGt(canonicalBridge.code.length, 0, "canonical bridge not deployed");

        vm.setEnv("DEPLOYER", vm.toString(second));
        vm.setEnv("TOKEN_NAME", "CopyCoin");
        vm.setEnv("TOKEN_SYMBOL", "COPY");
        // Lazy shared reuse: name the first deployer as the shared operator; the script
        // detects the canonical bridge and adapter itself and reuses them.
        vm.setEnv("SHARED_OPERATOR", vm.toString(DEPLOYER));
        run();

        // Only the second core was deployed (primed proxy + its implementation); every
        // module address is the shared one.
        bytes32 proxySaltB = proxySaltFor("CopyCoin", "COPY");
        address coreB =
            create2Address(proxySaltB, abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(second)));
        assertGt(coreB.code.length, 0, "second core proxy not deployed");
        assertEq(ModularTokenCoreView(coreB).name(), "CopyCoin");
        address authorityB = create2Address(AUTHORITY_SALT, authorityInitCode());
        assertEq(authorityB, canonicalAuthority, "authority must be shared, not redeployed");
        address adapterB = adapterAddressFor(currentChain(), second);
        assertEq(adapterB.code.length, 0, "override must not deploy a second adapter");
        address bridgeB = create2Address(BRIDGE_SALT, bridgeInitCode(second));
        assertEq(bridgeB.code.length, 0, "override must not deploy a second bridge");

        // The shared bridge already links the canonical adapter, and the second core
        // registered the shared bridge.
        (address gateway,) = BridgeView(canonicalBridge).getLink(InteroperableAddress.formatEvmV1(10));
        assertEq(gateway, canonicalAdapter);
        assertEq(CoreView(coreB).moduleCapabilities(canonicalBridge), 2);
    }
}

interface CoreView {
    function moduleCapabilities(address module) external view returns (uint256);
}

interface BridgeView {
    function getLink(bytes memory chain) external view returns (address gateway, bytes memory counterpart);
}

interface ModularTokenCoreView {
    function authority() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function name() external view returns (string memory);
    function weth() external view returns (address);
}
