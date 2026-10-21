// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";
import {PrimedForwarder} from "../src/utils/PrimedForwarder.sol";

interface ICreateX {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
}

/// @notice Fork regression tests for the address math in script/Deploy.s.sol against the
/// real CreateX on a mainnet fork. The primed forwarder is vanilla CREATE2 with constant
/// initcode (configuration is primed post-deploy), so the user-facing address is stable
/// across chains; the implementation is CREATE(proxy, nonce 1), also chain-stable.
contract CreateXForkTest is Test {
    address internal constant CREATEX = 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed;
    address internal constant MAINNET_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    // The deployer address used by deploy.sh, estimate-gas.sh, and the unit suite's
    // address-prediction anchor (tests/unit/deploy-address.test.mjs).
    address internal constant DEPLOYER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;

    bytes32 internal immutable PROXY_SALT = keccak256(abi.encodePacked("token:", "Token", ":", "TKN"));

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

    function implAddressFor(address proxy) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes2(0xd694), proxy, bytes1(0x01))))));
    }

    /// @notice The proxy deploys at the predicted CREATE2 address; priming CREATEs the
    /// implementation with the chain/user configuration at CREATE(proxy, 1), and the
    /// token answers through the proxy.
    function test_fork_primedForwarderAddressAndFlow() public {
        bytes memory proxyCode = abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(DEPLOYER));
        address predicted = create2Address(PROXY_SALT, proxyCode);
        vm.assume(predicted.code.length == 0);

        vm.prank(DEPLOYER);
        address proxyAddr = ICreateX(CREATEX).deployCreate2(PROXY_SALT, proxyCode);
        assertEq(proxyAddr, predicted, "CREATE2 proxy address mismatch");

        PrimedForwarder proxy = PrimedForwarder(payable(proxyAddr));
        assertFalse(proxy.primed());

        // Only the deployer may prime.
        vm.expectRevert(PrimedForwarder.NotDeployer.selector);
        proxy.prime(type(Token).creationCode, abi.encode(DEPLOYER, "Token", "TKN", MAINNET_WETH));

        vm.prank(DEPLOYER);
        address impl = proxy.prime(type(Token).creationCode, abi.encode(DEPLOYER, "Token", "TKN", MAINNET_WETH));
        assertEq(impl, implAddressFor(proxyAddr), "implementation must be CREATE(proxy, 1)");
        assertEq(proxy.implementation(), impl);

        // The token answers through the proxy with the primed configuration.
        Token token = Token(payable(proxyAddr));
        assertEq(token.name(), "Token");
        assertEq(token.symbol(), "TKN");
        assertEq(token.weth(), MAINNET_WETH);
        assertEq(token.owner(), DEPLOYER);
        assertEq(token.totalSupply(), 1_000_000_000_000_000_000);
    }

    /// @notice Fully-private deployment (plan, Phase F): a relayer (standing in for
    ///         RAILGUN's Relay Adapt) runs the whole batch — CreateX deployCreate2 plus
    ///         the signature-gated prime — and the deployer key only ever signs. The
    ///         proxy address depends on the deployer baked into the initcode, not on
    ///         msg.sender, so the address is identical to a direct deployment.
    function test_fork_fullyPrivateBatchViaRelayer() public {
        uint256 deployerKey = 0xD15EA5E;
        address deployerAddress = vm.addr(deployerKey);
        address relayer = address(0xBEEF);

        bytes memory proxyCode = abi.encodePacked(type(PrimedForwarder).creationCode, abi.encode(deployerAddress));
        address predicted = create2Address(PROXY_SALT, proxyCode);
        vm.assume(predicted.code.length == 0);

        // Step 1 of the batch: the relayer deploys the proxy through CreateX.
        vm.prank(relayer);
        address proxyAddr = ICreateX(CREATEX).deployCreate2(PROXY_SALT, proxyCode);
        assertEq(proxyAddr, predicted);

        // Step 2: the relayer primes with the deployer's EIP-191 signature over
        // (proxy, creationCode, config) — the deployer never sends a transaction.
        PrimedForwarder proxy = PrimedForwarder(payable(proxyAddr));
        bytes memory config = abi.encode(deployerAddress, "Token", "TKN", MAINNET_WETH);
        bytes32 payloadHash =
            keccak256(abi.encode(proxyAddr, keccak256(type(Token).creationCode), keccak256(config)));
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", payloadHash));
        (uint8 v, bytes32 r, bytes32 s_) = vm.sign(deployerKey, ethSigned);
        vm.prank(relayer);
        address impl = proxy.prime(type(Token).creationCode, config, abi.encodePacked(r, s_, v));
        assertEq(impl, implAddressFor(proxyAddr));

        Token token = Token(payable(proxyAddr));
        assertEq(token.name(), "Token");
        assertEq(token.owner(), deployerAddress, "the deployer key owns the token, not the relayer");
    }
}
