// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";
import {PrimedForwarder} from "../src/utils/PrimedForwarder.sol";
import {OwnedAuthority} from "../src/modules/OwnedAuthority.sol";
import {Safe} from "safe-smart-account/contracts/Safe.sol";
import {SafeL2} from "safe-smart-account/contracts/SafeL2.sol";
import {SafeProxy, SafeProxyFactory} from "safe-smart-account/contracts/proxies/SafeProxyFactory.sol";
import {CompatibilityFallbackHandler} from "safe-smart-account/contracts/handler/CompatibilityFallbackHandler.sol";
import {Enum} from "safe-smart-account/contracts/common/Enum.sol";

/// Ownership-to-a-public-account tests (master plan §6.1 T-1.2): every owner role accepts
/// a Safe, and the Safe is created through the real SafeProxyFactory from the pinned
/// safe-smart-account v1.4.1 lib — the same factory call the deploy panel issues.
/// The canonical factory addresses do not exist on Anvil, so the factory is deployed
/// from source here; on real chains the panel targets the canonical deployment.
contract SafeOwnershipTest is Test {
    SafeProxyFactory internal factory;
    address internal singleton = address(new Safe());
    address internal fallbackHandler = address(new CompatibilityFallbackHandler());

    address internal eoaOwner = makeAddr("safe-eoa");
    address internal safe;

    function setUp() public {
        factory = new SafeProxyFactory();
        safe = _createSafe(eoaOwner, 1, 1);
    }

    /// The panel's creation flow: createProxyWithNonce(singleton, setup(...), saltNonce).
    function _createSafe(address owner, uint256 threshold, uint256 saltNonce) internal returns (address) {
        bytes memory initializer = abi.encodeCall(
            Safe.setup,
            (
                _toArray(owner),
                threshold,
                address(0), // to — no setup module
                hex"", // data
                fallbackHandler,
                address(0), // paymentToken
                0, // payment
                payable(address(0)) // paymentReceiver
            )
        );
        return address(factory.createProxyWithNonce(singleton, initializer, saltNonce));
    }

    function _toArray(address a) internal pure returns (address[] memory arr) {
        arr = new address[](1);
        arr[0] = a;
    }

    function test_safe_is_deployed_and_owned() public view {
        assertTrue(safe.code.length != 0, "Safe proxy must have code");
        assertEq(Safe(payable(safe)).getOwners(), _toArray(eoaOwner));
        assertEq(Safe(payable(safe)).getThreshold(), 1);
    }

    /// Determinism: the salted factory call reproduces the same CREATE2 address.
    /// SafeProxyFactory 1.4.1 salt: keccak256(abi.encodePacked(keccak256(initializer), saltNonce)).
    function test_safe_address_is_predictable() public {
        uint256 saltNonce = 7;
        bytes memory initializer = abi.encodeCall(
            Safe.setup, (_toArray(eoaOwner), 1, address(0), hex"", fallbackHandler, address(0), 0, payable(address(0)))
        );
        address predicted = _predictSafe(singleton, initializer, saltNonce);
        SafeProxy proxy = factory.createProxyWithNonce(singleton, initializer, saltNonce);
        assertEq(address(proxy), predicted, "createProxyWithNonce must be CREATE2-predictable");
    }

    function _predictSafe(address sgl, bytes memory initializer, uint256 saltNonce) internal view returns (address) {
        bytes32 salt = keccak256(abi.encodePacked(keccak256(initializer), saltNonce));
        // SafeProxyFactory deploys creationCode ++ uint256(uint160(singleton)); the
        // initializer is a post-deploy call, not constructor data.
        bytes memory initCode = abi.encodePacked(factory.proxyCreationCode(), uint256(uint160(sgl)));
        bytes32 digest = keccak256(abi.encodePacked(bytes1(0xff), address(factory), salt, keccak256(initCode)));
        return address(uint160(uint256(digest)));
    }

    /// Legacy token: the owner constructor role accepts the Safe.
    function test_token_owner_can_be_a_safe() public {
        Token token = new Token(address(0), abi.encode(safe, "Token", "TKN", address(0)));
        assertEq(token.owner(), safe);
        assertEq(token.balanceOf(safe), token.totalSupply());
        // The Safe controls ownership: owner-gated calls authorize the Safe address.
        // (Executing through the Safe's execTransaction with owner signatures is
        // Safe-standard behavior covered by the lib's own suite; here we prove the
        // token authorizes the Safe itself.)
        address next = makeAddr("next-owner");
        vm.prank(safe);
        token.transferOwnership(next);
        assertEq(token.owner(), next);
    }

    /// Modular core: the authority's per-core owner is the Safe; only the Safe is
    /// authorized for owner-gated core operations.
    function test_modular_core_owner_can_be_a_safe() public {
        OwnedAuthority authority = new OwnedAuthority();
        PrimedForwarder proxy = new PrimedForwarder(address(this));
        bytes memory config = abi.encode(
            authority, abi.encode(safe), safe, "Token", "TKN", address(0)
        );
        ModularTokenCore core = ModularTokenCore(
            payable(address(proxy))
        );
        address impl = proxy.prime(type(ModularTokenCore).creationCode, config);
        assertTrue(impl.code.length != 0);
        assertEq(core.balanceOf(safe), core.totalSupply(), "initial supply goes to the Safe");
        assertEq(authority.ownerOf(address(core)), safe, "authority owner must be the Safe");

        // An owner-gated call from anyone but the Safe reverts; from the Safe it succeeds.
        address weth = makeAddr("weth-standin");
        vm.prank(eoaOwner); // the Safe's signer, but not the owner — must fail
        vm.expectRevert();
        core.setWeth(weth);
        vm.prank(safe);
        core.setWeth(weth);
        assertEq(address(core.weth()), weth);
    }

    /// Golden vector for the TS panel tests: the exact calldata the panel issues to the
    /// factory when creating a Safe, the factory's creation code, and the actually-deployed
    /// Safe address, so the TS prediction can be checked end-to-end against the real thing.
    function test_golden_vector_for_panel() public {
        bytes memory initializer = abi.encodeCall(
            Safe.setup, (_toArray(eoaOwner), 1, address(0), hex"", fallbackHandler, address(0), 0, payable(address(0)))
        );
        bytes memory calldata_ = abi.encodeWithSignature(
            "createProxyWithNonce(address,bytes,uint256)", singleton, initializer, uint256(7)
        );
        SafeProxy deployed = factory.createProxyWithNonce(singleton, initializer, 7);
        string memory json = string.concat(
            "{",
            '"singleton":', '"', vm.toString(singleton), '",',
            '"fallbackHandler":', '"', vm.toString(fallbackHandler), '",',
            '"factory":', '"', vm.toString(address(factory)), '",',
            '"owner":', '"', vm.toString(eoaOwner), '",',
            '"threshold":1,',
            '"saltNonce":"7",',
            '"proxyCreationCode":"', vm.toString(factory.proxyCreationCode()), '",',
            '"initializer":"', vm.toString(initializer), '",',
            '"calldata":"', vm.toString(calldata_), '",',
            '"deployedSafe":"', vm.toString(address(deployed)), '"',
            "}"
        );
        vm.writeFile("safe-tests/.golden/safe-panel.json", json);
    }
}

