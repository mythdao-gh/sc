// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {Token} from "../src/Token.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";
import {OwnedAuthority} from "../src/modules/OwnedAuthority.sol";
import {PrimedForwarder} from "../src/utils/PrimedForwarder.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {NullAuthority} from "../src/modules/NullAuthority.sol";
import {ModularTokenCore} from "../src/core/ModularTokenCore.sol";

/// @notice The primed forwarder: vanilla CREATE2 proxy, primed once with the chain/user
///         configuration, CREATEs the implementation itself, then forwards with regular
///         calls (sender suffix) and moves funds across the boundary.
contract PrimedForwarderTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant DEPLOYER = address(0xDEADBEEF);

    MockWETH internal weth;
    PrimedForwarder internal proxy;
    Token internal token; // the proxy address, typed as the token

    function setUp() public {
        weth = new MockWETH();
        proxy = new PrimedForwarder(DEPLOYER);
        vm.prank(DEPLOYER);
        proxy.prime(type(Token).creationCode, abi.encode(DEPLOYER, "Token", "TKN", address(weth)));
        token = Token(payable(address(proxy)));
        vm.prank(DEPLOYER);
        token.addMargin(IERC20(address(weth)), 3);
        vm.deal(ALICE, 100 ether);
    }

    function test_primeCreatesImplementationAtCreateNonceOne() public view {
        address expected =
            address(uint160(uint256(keccak256(abi.encodePacked(bytes2(0xd694), address(proxy), bytes1(0x01))))));
        assertEq(proxy.implementation(), expected);
        assertTrue(proxy.primed());
    }

    function test_primedConfigIsStored() public view {
        (address owner_, string memory name_, string memory symbol_, address weth_) =
            abi.decode(proxy.config(), (address, string, string, address));
        assertEq(owner_, DEPLOYER);
        assertEq(name_, "Token");
        assertEq(symbol_, "TKN");
        assertEq(weth_, address(weth));
    }

    function test_onlyDeployerCanPrime() public {
        PrimedForwarder fresh = new PrimedForwarder(DEPLOYER);
        vm.prank(ALICE);
        vm.expectRevert(PrimedForwarder.NotDeployer.selector);
        fresh.prime(type(Token).creationCode, abi.encode(DEPLOYER, "X", "X", address(0)));
    }

    function test_primeOnce() public {
        vm.prank(DEPLOYER);
        vm.expectRevert(PrimedForwarder.AlreadyPrimed.selector);
        proxy.prime(type(Token).creationCode, abi.encode(DEPLOYER, "X", "X", address(0)));
    }

    function test_fallbackRevertsBeforePriming() public {
        PrimedForwarder fresh = new PrimedForwarder(DEPLOYER);
        vm.expectRevert(PrimedForwarder.NotPrimed.selector);
        Token(payable(address(fresh))).name();
    }

    function test_forwardedReadsAndSenderResolution() public {
        assertEq(token.name(), "Token");
        assertEq(token.owner(), DEPLOYER, "the appended sender resolves for auth reads");
        // A stranger cannot act as the owner through the proxy.
        vm.prank(ALICE);
        vm.expectRevert();
        token.addMargin(IERC20(address(0xBEEF)), 1);
    }

    function test_erc20AllowanceTargetsTheProxy() public {
        // Users approve the user-facing proxy address; the implementation pulls funds
        // through the proxy (transferring them across to itself).
        weth.deposit{value: 10 ether}();
        weth.transfer(proxy.implementation(), 10 ether);
        weth.deposit{value: 1 ether}();
        weth.approve(address(proxy), 1 ether);
        uint256 minted = token.deposit(IERC20(address(weth)), 1 ether, ALICE, address(this));
        assertGt(minted, 0);
        assertEq(token.balanceOf(ALICE), minted);
        assertEq(weth.balanceOf(proxy.implementation()), 11 ether, "funds moved across to the implementation");
    }

    function test_depositEthThroughProxy() public {
        // Seed reserves directly at the implementation so the exchange rate is defined.
        weth.deposit{value: 10 ether}();
        weth.transfer(proxy.implementation(), 10 ether);

        vm.prank(ALICE);
        uint256 minted = token.depositEth{value: 1 ether}(ALICE);
        assertGt(minted, 0);
        assertEq(token.balanceOf(ALICE), minted);
        assertEq(weth.balanceOf(proxy.implementation()), 11 ether, "WETH lands at the implementation");

        vm.prank(ALICE);
        uint256 out = token.withdrawEth(minted, payable(ALICE));
        assertGt(out, 0);
        assertEq(weth.balanceOf(ALICE), 0, "ALICE receives native ETH, not WETH");
    }

    function test_plainEthSendThroughProxyAutoDeposits() public {
        weth.deposit{value: 10 ether}();
        weth.transfer(proxy.implementation(), 10 ether);
        vm.prank(ALICE);
        (bool ok,) = address(proxy).call{value: 1 ether}("");
        assertTrue(ok);
        assertGt(token.balanceOf(ALICE), 0, "plain ETH to the proxy auto-deposits for the sender");
    }

    function test_pullFromOnlyByImplementation() public {
        vm.expectRevert(PrimedForwarder.NotImplementation.selector);
        proxy.pullFrom(IERC20(address(weth)), ALICE, 1);
    }

    function test_directImplementationCallsBypassProxy() public {
        // The implementation is directly callable (sender = caller, no suffix): the
        // proxy is a convenience entrypoint, not a gate.
        Token impl = Token(payable(proxy.implementation()));
        assertEq(impl.name(), "Token");
        vm.prank(DEPLOYER);
        impl.addMargin(IERC20(address(0xBEEF)), 1);
        assertEq(impl.margin(address(0xBEEF)), 1);
    }

    function test_renounceThroughProxy() public {
        // Prime a modular core through a fresh forwarder, then renounce to NullAuthority.
        NullAuthority nullAuthority = new NullAuthority();
        OwnedAuthority authority = new OwnedAuthority();
        PrimedForwarder coreProxy = new PrimedForwarder(DEPLOYER);
        vm.prank(DEPLOYER);
        coreProxy.prime(
            type(ModularTokenCore).creationCode,
            abi.encode(authority, abi.encode(DEPLOYER), DEPLOYER, "Mod", "MOD", address(0))
        );
        ModularTokenCore core = ModularTokenCore(payable(address(coreProxy)));
        assertEq(authority.ownerOf(address(coreProxy)), DEPLOYER, "authority keyed by proxy");
        vm.prank(DEPLOYER);
        core.setAuthority(nullAuthority, "");
        assertEq(address(core.authority()), address(nullAuthority));
        vm.prank(DEPLOYER);
        vm.expectRevert();
        core.addMargin(IERC20(address(0xBEEF)), 1);
    }
}
