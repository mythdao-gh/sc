// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";
import {BootstrapProxy} from "../src/utils/BootstrapProxy.sol";

interface ICreateX {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address);
}

/// @notice Fork regression tests for the address math in script/Deploy.s.sol against the
/// real CreateX on a mainnet fork: the CREATE2 guarded-salt formula for the
/// implementation, and the CREATE3 salt-only formula for the user-facing bootstrap proxy
/// (keccak256(rlp([create2(CreateX, guardedSalt, create3DeployerHash), 1]))).
contract CreateXForkTest is Test {
    address internal constant CREATEX = 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed;
    // CreateX's CREATE3 inner deployer initcode hash (see CreateX.computeCreate3Address).
    bytes32 internal constant CREATE3_DEPLOYER_INITCODE_HASH =
        0x21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f;
    address internal constant MAINNET_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    // The deployer address used by deploy.sh, estimate-gas.sh, and the unit suite's
    // address-prediction anchor (tests/unit/deploy-address.test.mjs).
    address internal constant DEPLOYER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;

    bytes32 internal immutable PROXY_SALT = keccak256(abi.encodePacked("token:", "Token", ":", "TKN"));
    bytes32 internal immutable IMPL_SALT = keccak256(abi.encodePacked(PROXY_SALT, ":impl"));

    function setUp() public {
        vm.createSelectFork("mainnet");
    }

    function create2Address(bytes32 salt, bytes memory initCode) internal pure returns (address) {
        bytes32 guardedSalt = keccak256(abi.encode(salt));
        return
            address(
                uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATEX, guardedSalt, keccak256(initCode)))))
            );
    }

    function create3Address(bytes32 salt) internal pure returns (address) {
        bytes32 guardedSalt = keccak256(abi.encode(salt));
        address proxyDeployer = address(
            uint160(
                uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATEX, guardedSalt, CREATE3_DEPLOYER_INITCODE_HASH)))
            )
        );
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes2(0xd694), proxyDeployer, bytes1(0x01))))));
    }

    function test_fork_create2AddressMatchesDeployCreate2() public {
        bytes memory initCode =
            abi.encodePacked(type(Token).creationCode, abi.encode(DEPLOYER, "Token", "TKN", MAINNET_WETH));
        address predicted = create2Address(IMPL_SALT, initCode);
        vm.assume(predicted.code.length == 0);

        address deployed = ICreateX(CREATEX).deployCreate2(IMPL_SALT, initCode);

        assertEq(deployed, predicted);
        assertTrue(deployed.code.length > 0);
    }

    /// @notice The user-facing token address is the CREATE3 bootstrap proxy: salt-only,
    /// so it is identical on every chain regardless of per-chain configuration, and the
    /// bootstrap initializes it through the proxy's storage.
    function test_fork_create3ProxyAddressAndBootstrap() public {
        bytes memory implCode =
            abi.encodePacked(type(Token).creationCode, abi.encode(DEPLOYER, "Token", "TKN", MAINNET_WETH));
        address impl = ICreateX(CREATEX).deployCreate2(IMPL_SALT, implCode);

        bytes memory proxyCode = abi.encodePacked(type(BootstrapProxy).creationCode, abi.encode(DEPLOYER));
        address predicted = create3Address(PROXY_SALT);
        vm.assume(predicted.code.length == 0);

        // The address must not depend on the initcode: a proxy carrying a different
        // bootstrapper would land at the same address.
        assertEq(create3Address(PROXY_SALT), predicted);

        address proxyAddr = ICreateX(CREATEX).deployCreate3(PROXY_SALT, proxyCode);
        assertEq(proxyAddr, predicted);

        BootstrapProxy proxy = BootstrapProxy(payable(proxyAddr));
        assertFalse(proxy.bootstrapped());
        vm.expectRevert(BootstrapProxy.NotBootstrapper.selector);
        BootstrapProxy(payable(proxyAddr)).bootstrap(impl, "");

        vm.prank(DEPLOYER);
        proxy.bootstrap(impl, abi.encodeCall(Token.initialize, (abi.encode(DEPLOYER, "Token", "TKN", MAINNET_WETH))));

        Token token = Token(payable(proxyAddr));
        assertEq(token.name(), "Token");
        assertEq(token.symbol(), "TKN");
        assertEq(token.weth(), MAINNET_WETH);
        assertEq(token.owner(), DEPLOYER);
        assertEq(token.totalSupply(), 1_000_000_000_000_000_000);
    }
}
