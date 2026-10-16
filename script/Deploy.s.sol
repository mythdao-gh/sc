// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.13;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {Token} from "../src/Token.sol";
import {BootstrapProxy} from "../src/utils/BootstrapProxy.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {AxelarGatewayAdapter} from "@openzeppelin/community-contracts/crosschain/axelar/AxelarGatewayAdapter.sol";
import {IAxelarGateway} from "@axelar-network/axelar-gmp-sdk-solidity/contracts/interfaces/IAxelarGateway.sol";

interface ICreateX {
    struct Values {
        uint256 constructorAmount;
        uint256 initCallAmount;
    }
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address);
    function computeCreate2Address(bytes32 salt, bytes32 initCodeHash) external view returns (address);
    function deployCreate2AndInit(
        bytes32 salt,
        bytes memory initCode,
        bytes memory data,
        Values memory values,
        address refundAddress
    ) external payable returns (address newContract);
}

contract DeployScript is Script {
    // CreateX is deployed at the same address on all chains
    ICreateX constant CREATEX = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);
    bytes32 constant ADAPTER_SALT = keccak256("modular-axelar-adapter");
    /// @dev CreateX's CREATE3 inner deployer initcode hash (see CreateX.computeCreate3Address).
    bytes32 internal constant CREATE3_DEPLOYER_INITCODE_HASH =
        0x21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f;

    /// The user-facing proxy address derives from the brand only (salt-only CREATE3), so
    /// it is identical on every chain regardless of per-chain configuration like WETH.
    function proxySaltFor(string memory name, string memory symbol) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("token:", name, ":", symbol));
    }

    function implSaltFor(bytes32 proxySalt) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(proxySalt, ":impl"));
    }

    struct ChainConfig {
        uint256 chainId;
        string axelarId;
        address axelarGateway;
        address weth;
        address usdc;
    }

    /// @notice Production deploy targets. Axelar addresses from
    /// https://github.com/axelarnetwork/axelar-contract-deployments (axelar-chains-config/info/mainnet.json);
    /// WETH/USDC are the canonical per-chain addresses.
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

    function adapterInitCode(address axelarGateway, address owner) internal pure returns (bytes memory) {
        return
            abi.encodePacked(type(AxelarGatewayAdapter).creationCode, abi.encode(IAxelarGateway(axelarGateway), owner));
    }

    /// @dev CreateX guards caller-supplied "random" salts in deployCreate2 as keccak256(salt)
    /// (verified against the deployed contract's ContractCreation event on a mainnet fork; its
    /// own computeCreate2Address does NOT apply this guard).
    function create2Address(bytes32 salt, bytes memory initCode) internal pure returns (address) {
        bytes32 guardedSalt = keccak256(abi.encode(salt));
        return address(
            uint160(
                uint256(keccak256(abi.encodePacked(bytes1(0xff), address(CREATEX), guardedSalt, keccak256(initCode))))
            )
        );
    }

    /// @notice Deterministic adapter address for a given chain: the Axelar gateway address differs
    /// on Ethereum vs the L2s, so the adapter address differs there as well.
    function adapterAddressFor(ChainConfig memory cfg, address owner) internal pure returns (address) {
        return create2Address(ADAPTER_SALT, adapterInitCode(cfg.axelarGateway, owner));
    }

    function deployCreate2Once(bytes32 salt, bytes memory initCode) internal returns (address addr) {
        addr = create2Address(salt, initCode);
        if (addr.code.length == 0) {
            require(CREATEX.deployCreate2(salt, initCode) == addr, "CreateX address mismatch");
        } else {
            console.log("already deployed:", addr);
        }
    }

    /// @dev CREATE3 via CreateX: keccak256(rlp([create2(CreateX, guardedSalt, create3DeployerHash), 1])).
    function create3Address(bytes32 salt) internal view returns (address) {
        bytes32 guardedSalt = keccak256(abi.encode(salt));
        address proxyDeployer = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), address(CREATEX), guardedSalt, CREATE3_DEPLOYER_INITCODE_HASH)
                    )
                )
            )
        );
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes2(0xd694), proxyDeployer, bytes1(0x01))))));
    }

    function deployCreate3Once(bytes32 salt, bytes memory initCode) internal returns (address addr) {
        addr = create3Address(salt);
        if (addr.code.length == 0) {
            require(CREATEX.deployCreate3(salt, initCode) == addr, "CreateX CREATE3 address mismatch");
        } else {
            console.log("already deployed:", addr);
        }
    }

    function run() public {
        address deployer = vm.envAddress("DEPLOYER");
        ChainConfig memory local = currentChain();
        ChainConfig[] memory all = chains();
        string memory name = vm.envOr("TOKEN_NAME", string("Token"));
        string memory symbol = vm.envOr("TOKEN_SYMBOL", string("TKN"));
        bytes32 proxySalt = proxySaltFor(name, symbol);

        vm.startBroadcast(deployer);

        // Implementation via CREATE2 (per-chain config baked in; address may differ per
        // chain), then the CREATE3 bootstrap proxy whose address is the user-facing token
        // address: salt-only, stable on every chain.
        Token impl = Token(
            payable(deployCreate2Once(
                    implSaltFor(proxySalt),
                    abi.encodePacked(type(Token).creationCode, abi.encode(deployer, name, symbol, local.weth))
                ))
        );
        BootstrapProxy proxy = BootstrapProxy(
            payable(deployCreate3Once(
                    proxySalt, abi.encodePacked(type(BootstrapProxy).creationCode, abi.encode(deployer))
                ))
        );
        if (!proxy.bootstrapped()) {
            proxy.bootstrap(
                address(impl), abi.encodeCall(Token.initialize, (abi.encode(deployer, name, symbol, local.weth)))
            );
        }
        Token token = Token(payable(address(proxy)));
        AxelarGatewayAdapter adapter =
            AxelarGatewayAdapter(deployCreate2Once(ADAPTER_SALT, adapterInitCode(local.axelarGateway, deployer)));

        for (uint256 i = 0; i < all.length; ++i) {
            ChainConfig memory remote = all[i];
            if (remote.chainId == block.chainid) continue;

            // Teach the adapter the ERC-7930 <> Axelar chain name equivalence and the address of
            // the adapter instance on the remote chain (needed for both sending and receiving).
            try adapter.getAxelarChain(InteroperableAddress.formatEvmV1(remote.chainId)) returns (string memory) {}
            catch {
                adapter.registerChainEquivalence(InteroperableAddress.formatEvmV1(remote.chainId), remote.axelarId);
            }
            try adapter.getRemoteGateway(InteroperableAddress.formatEvmV1(remote.chainId)) returns (bytes memory) {}
            catch {
                adapter.registerRemoteGateway(
                    InteroperableAddress.formatEvmV1(remote.chainId, adapterAddressFor(remote, deployer))
                );
            }

            // Link the token to its counterpart through the adapter. Skip when the link
            // already points at this adapter so reuse runs stay cheap.
            bytes memory chainOnly = InteroperableAddress.formatEvmV1(remote.chainId);
            try token.getLink(chainOnly) returns (address gateway, bytes memory) {
                if (gateway != address(adapter)) token.addChain(address(adapter), remote.chainId);
            } catch {
                token.addChain(address(adapter), remote.chainId);
            }
        }

        // Margins accumulate by design; only set them on a fresh token.
        if (token.margin(local.weth) == 0) token.addMargin(IERC20(local.weth), 3);
        if (token.margin(local.usdc) == 0) token.addMargin(IERC20(local.usdc), 2);

        vm.stopBroadcast();
        console.log("token:", address(token));
        console.log("adapter:", address(adapter));
    }
}
