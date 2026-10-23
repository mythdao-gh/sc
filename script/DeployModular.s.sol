// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "openzeppelin-contracts/contracts/interfaces/IERC4626.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {AxelarGatewayAdapter} from "@openzeppelin/community-contracts/crosschain/axelar/AxelarGatewayAdapter.sol";
import {IAxelarGateway} from "@axelar-network/axelar-gmp-sdk-solidity/contracts/interfaces/IAxelarGateway.sol";
import {CrosschainLinked} from "openzeppelin-contracts/contracts/crosschain/CrosschainLinked.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";
import {PrimedForwarder} from "../src/utils/PrimedForwarder.sol";
import {OwnedAuthority} from "../src/modules/OwnedAuthority.sol";
import {NullAuthority} from "../src/modules/NullAuthority.sol";
import {ERC7786BridgeModule} from "../src/modules/ERC7786BridgeModule.sol";
import {ERC4626PositionModule} from "../src/modules/ERC4626PositionModule.sol";
import {IAuthorityModule} from "../src/interfaces/IAuthorityModule.sol";
import {ModuleCapabilities} from "../src/interfaces/IModule.sol";

interface ICreateX {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
}

/// @notice Deploys the modular topology (authority, core, bridge, adapter, positions)
/// deterministically via CreateX. PROFILE=minimal skips bridge/adapter/positions.
/// FINALIZE=1 freezes the module set; RENOUNCE=1 points the core at NullAuthority.
contract DeployModularScript is Script {
    ICreateX constant CREATEX = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);

    bytes32 constant CORE_SALT = keccak256("modular-core");
    bytes32 constant AUTHORITY_SALT = keccak256("modular-authority");
    bytes32 constant NULL_AUTHORITY_SALT = keccak256("modular-null-authority");
    bytes32 constant BRIDGE_SALT = keccak256("modular-bridge");
    bytes32 constant ADAPTER_SALT = keccak256("modular-axelar-adapter");

    struct ChainConfig {
        uint256 chainId;
        string axelarId;
        address axelarGateway;
        address weth;
        address usdc;
    }

    function chains() internal pure returns (ChainConfig[] memory all) {
        all = new ChainConfig[](4);
        all[0] = ChainConfig(
            1,
            "Ethereum",
            0x4F4495243837681061C4743b74B3eEdf548D56A5,
            0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
            0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
        );
        all[1] = ChainConfig(
            10,
            "optimism",
            0xe432150cce91c13a887f7D836923d5597adD8E31,
            0x4200000000000000000000000000000000000006,
            0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85
        );
        all[2] = ChainConfig(
            42161,
            "arbitrum",
            0xe432150cce91c13a887f7D836923d5597adD8E31,
            0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
            0xaf88d065e77c8cC2239327C5EDb3A432268e5831
        );
        all[3] = ChainConfig(
            8453,
            "base",
            0xe432150cce91c13a887f7D836923d5597adD8E31,
            0x4200000000000000000000000000000000000006,
            0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
        );
    }

    function currentChain() internal view returns (ChainConfig memory) {
        ChainConfig[] memory all = chains();
        for (uint256 i = 0; i < all.length; ++i) {
            if (all[i].chainId == block.chainid) return all[i];
        }
        revert("unsupported chain");
    }

    /// @dev CreateX guards caller-supplied "random" salts as keccak256(salt); see Deploy.s.sol.
    function create2Address(bytes32 salt, bytes memory initCode) internal pure returns (address) {
        bytes32 guardedSalt = keccak256(abi.encode(salt));
        return address(
            uint160(
                uint256(keccak256(abi.encodePacked(bytes1(0xff), address(CREATEX), guardedSalt, keccak256(initCode))))
            )
        );
    }

    function authorityInitCode() internal pure returns (bytes memory) {
        return type(OwnedAuthority).creationCode;
    }

    function nullAuthorityInitCode() internal pure returns (bytes memory) {
        return type(NullAuthority).creationCode;
    }

    function coreInitCode(
        address authority,
        bytes memory authorityData,
        address holder,
        string memory name,
        string memory symbol,
        address weth
    ) internal pure returns (bytes memory) {
        return abi.encodePacked(
            type(ModularTokenCore).creationCode,
            abi.encode(IAuthorityModule(authority), authorityData, holder, name, symbol, weth)
        );
    }

    /// @dev The bridge is multi-tenant: its initcode carries only the operator (the
    ///      first deployer), so one canonical bridge address can serve every project.
    function bridgeInitCode(address operator) internal pure returns (bytes memory) {
        return
            abi.encodePacked(
                type(ERC7786BridgeModule).creationCode, abi.encode(operator, new CrosschainLinked.Link[](0))
            );
    }

    function adapterInitCode(address axelarGateway, address owner) internal pure returns (bytes memory) {
        return
            abi.encodePacked(type(AxelarGatewayAdapter).creationCode, abi.encode(IAxelarGateway(axelarGateway), owner));
    }

    function adapterAddressFor(ChainConfig memory cfg, address owner) internal pure returns (address) {
        return create2Address(ADAPTER_SALT, adapterInitCode(cfg.axelarGateway, owner));
    }

    function _registerPosition(ModularTokenCore core, IERC20 asset, IERC4626 vault_, string memory overrideEnv)
        internal
    {
        if (address(core.positionModule(asset)) != address(0)) return;
        address override_ = vm.envOr(overrideEnv, address(0));
        ERC4626PositionModule positions = override_ != address(0)
            ? ERC4626PositionModule(override_)
            : ERC4626PositionModule(
                deployCreate2Once(
                    keccak256(abi.encodePacked("modular-position", address(asset))),
                    abi.encodePacked(type(ERC4626PositionModule).creationCode, abi.encode(asset, vault_))
                )
            );
        core.registerPositionModule(asset, positions);
    }

    /// The user-facing proxy salt derives from the brand only; the proxy's initcode is
    /// constant per deployer (configuration is primed post-deploy), so the CREATE2 proxy
    /// address is identical on every chain regardless of per-chain configuration like WETH.
    function proxySaltFor(string memory name, string memory symbol) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("modular-core:", name, ":", symbol));
    }

    function deployCreate2Once(bytes32 salt, bytes memory initCode) internal returns (address addr) {
        addr = create2Address(salt, initCode);
        if (addr.code.length == 0) {
            require(CREATEX.deployCreate2(salt, initCode) == addr, "CreateX address mismatch");
        } else {
            console.log("already deployed:", addr);
        }
    }

    function run() public {
        address deployer = vm.envAddress("DEPLOYER");
        // OWNER (empty/unset = deployer) receives every ownership role: the authority owner,
        // the core holder, and the adapter/bridge owner. Recommended: a Safe or another
        // multisig the deploy key only participates in — ownership must outlive the deploy
        // key. The adapter/bridge CREATE2 initcodes bake the owner in, so OWNER ≠ deployer
        // shifts those addresses; remote-chain registrations use the same owner. Note:
        // finalize/renounce are owner-only calls, so with an external OWNER they must be
        // executed from the owner (e.g. as Safe transactions) after deployment — the script
        // skips them with a notice in that case.
        string memory ownerText = vm.envOr("OWNER", string(""));
        address owner = bytes(ownerText).length == 0 ? deployer : vm.parseAddress(ownerText);
        require(owner != address(0), "OWNER must not be the zero address");
        bool ownerIsBroadcaster = owner == deployer;
        string memory profile = vm.envOr("PROFILE", string("full"));
        bool minimal = keccak256(bytes(profile)) == keccak256("minimal");
        bool infraOnly = keccak256(bytes(profile)) == keccak256("infra");
        bool finalize = vm.envOr("FINALIZE", false);
        bool renounce = vm.envOr("RENOUNCE", false);
        string memory name = vm.envOr("TOKEN_NAME", string("Token"));
        string memory symbol = vm.envOr("TOKEN_SYMBOL", string("TKN"));
        // Feature flags (deploy-time, not runtime): by default the token is configured
        // byte-identically on every chain — WETH stays unset, so ETH wrapping is
        // disabled until the authority calls setWeth. DIFFERENT_PER_CHAIN=1 declares the
        // deployment intentionally diverges per chain and primes the local WETH.
        bool differentPerChain = vm.envOr("DIFFERENT_PER_CHAIN", false);
        // FEATURE_POSITIONS=1 deploys/registers the per-asset EIP-4626 position modules
        // (requires WETH_VAULT/USDC_VAULT); default off so deployers only pay for what
        // they wire.
        bool featurePositions = vm.envOr("FEATURE_POSITIONS", false);

        ChainConfig memory local = currentChain();
        address wethConfig = differentPerChain ? local.weth : address(0);
        ChainConfig[] memory all = chains();

        vm.startBroadcast(deployer);

        if (infraOnly) {
            // Bootstrap the shared infrastructure once per chain: the multi-tenant
            // authority and null authority, the Axelar adapter (with its global
            // registrations), and the multi-tenant bridge (with its links). Other
            // projects then deploy only their core, via ADAPTER_ADDRESS/BRIDGE_ADDRESS.
            address infraAuthority = deployCreate2Once(AUTHORITY_SALT, authorityInitCode());
            address infraNull = deployCreate2Once(NULL_AUTHORITY_SALT, nullAuthorityInitCode());
            AxelarGatewayAdapter sharedAdapter =
                AxelarGatewayAdapter(deployCreate2Once(ADAPTER_SALT, adapterInitCode(local.axelarGateway, owner)));
            ERC7786BridgeModule sharedBridge =
                ERC7786BridgeModule(deployCreate2Once(BRIDGE_SALT, bridgeInitCode(owner)));
            for (uint256 i = 0; i < all.length; ++i) {
                ChainConfig memory remote = all[i];
                if (remote.chainId == block.chainid) continue;
                try sharedAdapter.getAxelarChain(InteroperableAddress.formatEvmV1(remote.chainId)) returns (
                    string memory
                ) {}
                catch {
                    sharedAdapter.registerChainEquivalence(
                        InteroperableAddress.formatEvmV1(remote.chainId), remote.axelarId
                    );
                }
                try sharedAdapter.getRemoteGateway(InteroperableAddress.formatEvmV1(remote.chainId)) returns (
                    bytes memory
                ) {}
                catch {
                    sharedAdapter.registerRemoteGateway(
                        InteroperableAddress.formatEvmV1(remote.chainId, adapterAddressFor(remote, owner))
                    );
                }
                bytes memory chainOnly = InteroperableAddress.formatEvmV1(remote.chainId);
                try sharedBridge.getLink(chainOnly) returns (address gateway, bytes memory) {
                    if (gateway != address(sharedAdapter)) {
                        sharedBridge.addChain(address(sharedAdapter), remote.chainId);
                    }
                } catch {
                    sharedBridge.addChain(address(sharedAdapter), remote.chainId);
                }
            }
            vm.stopBroadcast();
            console.log("authority:", infraAuthority);
            console.log("nullAuthority:", infraNull);
            console.log("adapter:", address(sharedAdapter));
            console.log("bridge:", address(sharedBridge));
            return;
        }

        address authority = deployCreate2Once(AUTHORITY_SALT, authorityInitCode());
        address nullAuthority = deployCreate2Once(NULL_AUTHORITY_SALT, nullAuthorityInitCode());
        // The primed forwarder is vanilla CREATE2 with constant initcode (only the
        // deployer is baked in), so its address is identical on every chain. Priming it
        // makes it CREATE the implementation itself with the chain-specific (WETH) and
        // user (authority, brand) configuration.
        bytes32 proxySalt = proxySaltFor(name, symbol);
        PrimedForwarder coreProxy = PrimedForwarder(
            payable(deployCreate2Once(
                    proxySalt, abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(deployer))
                ))
        );
        if (!coreProxy.primed()) {
            coreProxy.prime(
                type(ModularTokenCore).creationCode,
                abi.encode(authority, abi.encode(owner), owner, name, symbol, wethConfig)
            );
        }
        ModularTokenCore core = ModularTokenCore(payable(address(coreProxy)));

        ERC7786BridgeModule bridge;
        AxelarGatewayAdapter adapter;
        // ADAPTER_ADDRESS / BRIDGE_ADDRESS reuse the canonical shared modules: the ERC-7786
        // gateway adapter and the multi-tenant bridge are infrastructure every project
        // can share. Overrides skip deployment and all of their one-time registrations.
        address adapterOverride = vm.envOr("ADAPTER_ADDRESS", address(0));
        address bridgeOverride = vm.envOr("BRIDGE_ADDRESS", address(0));
        // Lazy shared reuse: SHARED_OPERATOR names the operator whose canonical bridge
        // and adapter this deployment reuses when they already exist on this chain, so a
        // second deployer never pays for shared infrastructure twice. Exact overrides win.
        address sharedOperator = vm.envOr("SHARED_OPERATOR", address(0));
        if (sharedOperator != address(0)) {
            if (adapterOverride == address(0)) {
                address candidate = adapterAddressFor(local, sharedOperator);
                if (candidate.code.length > 0) adapterOverride = candidate;
            }
            if (bridgeOverride == address(0)) {
                address candidate = create2Address(BRIDGE_SALT, bridgeInitCode(sharedOperator));
                if (candidate.code.length > 0) bridgeOverride = candidate;
            }
        }
        if (!minimal) {
            bridge = bridgeOverride != address(0)
                ? ERC7786BridgeModule(bridgeOverride)
                : ERC7786BridgeModule(deployCreate2Once(BRIDGE_SALT, bridgeInitCode(owner)));
            adapter = adapterOverride != address(0)
                ? AxelarGatewayAdapter(adapterOverride)
                : AxelarGatewayAdapter(deployCreate2Once(ADAPTER_SALT, adapterInitCode(local.axelarGateway, owner)));

            if (core.moduleCapabilities(address(bridge)) == 0) {
                core.registerModule(address(bridge), ModuleCapabilities.MINT_BURN);
            }

            for (uint256 i = 0; i < all.length; ++i) {
                ChainConfig memory remote = all[i];
                if (remote.chainId == block.chainid) continue;

                if (adapterOverride == address(0)) {
                    try adapter.getAxelarChain(InteroperableAddress.formatEvmV1(remote.chainId)) returns (
                        string memory
                    ) {}
                    catch {
                        adapter.registerChainEquivalence(
                            InteroperableAddress.formatEvmV1(remote.chainId), remote.axelarId
                        );
                    }
                    try adapter.getRemoteGateway(InteroperableAddress.formatEvmV1(remote.chainId)) returns (
                        bytes memory
                    ) {}
                    catch {
                        adapter.registerRemoteGateway(
                            InteroperableAddress.formatEvmV1(remote.chainId, adapterAddressFor(remote, deployer))
                        );
                    }
                }
                // Links are bridge-operator config; only a fresh bridge deployment needs them.
                if (bridgeOverride == address(0)) {
                    bytes memory chainOnly = InteroperableAddress.formatEvmV1(remote.chainId);
                    try bridge.getLink(chainOnly) returns (address gateway, bytes memory) {
                        if (gateway != address(adapter)) bridge.addChain(address(adapter), remote.chainId);
                    } catch {
                        bridge.addChain(address(adapter), remote.chainId);
                    }
                }
            }

            // Margins accumulate by design; only set them on a fresh core.
            if (core.margin(IERC20(local.weth)) == 0) core.addMargin(IERC20(local.weth), 3);
            if (core.margin(IERC20(local.usdc)) == 0) core.addMargin(IERC20(local.usdc), 2);

            // Optional EIP-4626 reserve positions (FEATURE_POSITIONS=1). Modules are
            // per-asset but shared: one canonical instance per asset vaults for every
            // core, so the per-asset salt gives every project the same module address.
            address wethVault = featurePositions ? vm.envOr("WETH_VAULT", address(0)) : address(0);
            address usdcVault = featurePositions ? vm.envOr("USDC_VAULT", address(0)) : address(0);
            if (wethVault != address(0)) {
                _registerPosition(core, IERC20(local.weth), IERC4626(wethVault), "POSITION_MODULE_WETH");
            }
            if (usdcVault != address(0)) {
                _registerPosition(core, IERC20(local.usdc), IERC4626(usdcVault), "POSITION_MODULE_USDC");
            }
        }

        // finalize/renounce are owner-only: with an external OWNER (e.g. a Safe) they must
        // run as owner transactions, not from the broadcaster.
        if (finalize && !ownerIsBroadcaster) {
            console.log("FINALIZE skipped: OWNER is an external account; run finalizeModuleSet from the owner");
        }
        if (finalize && ownerIsBroadcaster && !core.moduleSetFinalized()) core.finalizeModuleSet();
        if (renounce && !ownerIsBroadcaster) {
            console.log("RENOUNCE skipped: OWNER is an external account; run setAuthority(nullAuthority) from the owner");
        }
        if (renounce && ownerIsBroadcaster && address(core.authority()) != nullAuthority) {
            core.setAuthority(IAuthorityModule(nullAuthority), "");
        }

        vm.stopBroadcast();
        console.log("authority:", authority);
        console.log("nullAuthority:", nullAuthority);
        console.log("core:", address(core));
        if (!minimal) {
            console.log("bridge:", address(bridge));
            console.log("adapter:", address(adapter));
        }
    }
}
