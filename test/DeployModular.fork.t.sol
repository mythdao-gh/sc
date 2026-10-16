// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {DeployModularScript} from "../script/DeployModular.s.sol";
import {BootstrapProxy} from "../src/utils/BootstrapProxy.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";

interface ICreateXDeploy {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address);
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
        address authority = assertPredictedDeployment(AUTHORITY_SALT, authorityInitCode());
        assertPredictedDeployment(NULL_AUTHORITY_SALT, nullAuthorityInitCode());
        // The core ships as implementation (CREATE2, config-bound) plus the user-facing
        // bootstrap proxy (CREATE3, salt-only: stable across chains for the brand).
        bytes32 proxySalt = proxySaltFor("Token", "TKN");
        assertPredictedDeployment(
            implSaltFor(proxySalt),
            coreInitCode(authority, abi.encode(DEPLOYER), DEPLOYER, "Token", "TKN", currentChain().weth)
        );
        assertPredictedDeployment(BRIDGE_SALT, bridgeInitCode(DEPLOYER));
        assertPredictedDeployment(ADAPTER_SALT, adapterInitCode(currentChain().axelarGateway, DEPLOYER));

        vm.startPrank(DEPLOYER);
        address proxyAddr = ICreateXDeploy(address(CREATEX))
            .deployCreate3(proxySalt, abi.encodePacked(type(BootstrapProxy).creationCode, abi.encode(DEPLOYER)));
        vm.stopPrank();
        assertEq(proxyAddr, create3Address(proxySalt), "CREATE3 proxy address mismatch");

        BootstrapProxy proxy = BootstrapProxy(payable(proxyAddr));
        address impl = create2Address(
            implSaltFor(proxySalt),
            coreInitCode(authority, abi.encode(DEPLOYER), DEPLOYER, "Token", "TKN", currentChain().weth)
        );
        vm.prank(DEPLOYER);
        proxy.bootstrap(
            impl,
            abi.encodeCall(
                ModularTokenCore.initialize,
                (abi.encode(authority, abi.encode(DEPLOYER), DEPLOYER, "Token", "TKN", currentChain().weth))
            )
        );

        // The deployed core (via the proxy) is wired to the deployed authority and holder.
        ModularTokenCoreView coreView = ModularTokenCoreView(proxyAddr);
        assertEq(address(coreView.authority()), authority);
        assertEq(coreView.balanceOf(DEPLOYER), coreView.totalSupply());
        assertEq(coreView.name(), "Token");
        assertEq(coreView.weth(), currentChain().weth);
    }

    /// @notice A second deployer reuses every shared module: the overrides deploy only
    /// their core (plus its registration and margins); authority, bridge, and adapter
    /// are all shared with the existing deployment.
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
        vm.setEnv("ADAPTER_ADDRESS", vm.toString(canonicalAdapter));
        vm.setEnv("BRIDGE_ADDRESS", vm.toString(canonicalBridge));
        run();

        // Only the second core was deployed (impl + CREATE3 proxy); every module
        // address is the shared one.
        bytes32 proxySaltB = proxySaltFor("CopyCoin", "COPY");
        address coreB = create3Address(proxySaltB);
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
