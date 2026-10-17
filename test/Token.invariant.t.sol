// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {InteroperableAddress} from "openzeppelin-contracts/contracts/utils/draft-InteroperableAddress.sol";
import {Token} from "../src/Token.sol";
import {MockGateway} from "./mocks/MockGateway.sol";
import {MockUnderlying} from "./mocks/MockUnderlying.sol";

contract TokenInvariantHandler is Test {
    uint256 internal constant ACTOR_COUNT = 3;
    uint256 internal constant MIN_DEPOSIT = 1_000_000;
    uint256 public constant REMOTE_CHAIN_ID = 2;

    Token public immutable token;
    MockUnderlying public immutable underlying;
    MockGateway public immutable gateway;
    address[ACTOR_COUNT] public actors;
    uint256 public calls;

    constructor(Token token_, MockUnderlying underlying_, MockGateway gateway_) {
        token = token_;
        underlying = underlying_;
        gateway = gateway_;
        actors[0] = address(0xA11CE);
        actors[1] = address(0xB0B);
        actors[2] = address(0xCA01);
    }

    function actor(uint256 seed) internal view returns (address) {
        return actors[seed % ACTOR_COUNT];
    }

    function actTransfer(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 balance = token.balanceOf(from);
        if (balance == 0) return;

        uint256 amount = bound(rawAmount, 0, balance);
        vm.prank(from);
        token.transfer(to, amount);
        ++calls;
    }

    function actTransferFrom(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 balance = token.balanceOf(from);
        if (balance == 0) return;

        uint256 amount = bound(rawAmount, 0, balance);
        vm.prank(from);
        token.approve(address(this), amount);
        vm.prank(address(this));
        token.transferFrom(from, to, amount);
        ++calls;
    }

    function actDeposit(uint256 sourceSeed, uint256 targetSeed, uint256 rawAmount) external {
        address source = actor(sourceSeed);
        address target = actor(targetSeed);
        uint256 maximum = underlying.balanceOf(source);
        if (maximum < MIN_DEPOSIT) return;

        uint256 amount = bound(rawAmount, MIN_DEPOSIT, maximum);
        vm.prank(source);
        underlying.approve(address(token), amount);
        vm.prank(source);
        try token.deposit(underlying, amount, target, source) returns (uint256) {
            ++calls;
        } catch {}
    }

    function actWithdraw(uint256 actorSeed, uint256 targetSeed, uint256 rawAmount) external {
        address source = actor(actorSeed);
        address target = actor(targetSeed);
        uint256 balance = token.balanceOf(source);
        if (balance == 0) return;

        uint256 amount = bound(rawAmount, 1, balance);
        vm.prank(source);
        try token.widthdraw(underlying, amount, target) returns (uint256) {
            ++calls;
        } catch {}
    }

    function actWithdrawApprove(uint256 actorSeed, uint256 targetSeed, uint256 rawAmount) external {
        address source = actor(actorSeed);
        address target = actor(targetSeed);
        uint256 balance = token.balanceOf(source);
        if (balance == 0) return;

        uint256 amount = bound(rawAmount, 1, balance);
        vm.prank(source);
        try token.widthdrawApprove(underlying, amount, target) returns (uint256) {
            ++calls;
        } catch {}
    }

    function actCrosschainSend(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 balance = token.balanceOf(from);
        if (balance == 0) return;

        uint256 amount = bound(rawAmount, 1, balance);
        vm.prank(from);
        token.crosschainTransfer(InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, to), amount);
        ++calls;
    }

    function actCrosschainReceive(uint256 fromSeed, uint256 toSeed, uint256 rawAmount) external {
        address from = actor(fromSeed);
        address to = actor(toSeed);
        uint256 amount = bound(rawAmount, 1, 10 ether);
        bytes32 receiveId = keccak256(abi.encode(calls, fromSeed, amount));
        bytes memory sender = InteroperableAddress.formatEvmV1(REMOTE_CHAIN_ID, address(token));
        bytes memory payload =
            abi.encode(InteroperableAddress.formatEvmV1(block.chainid, from), abi.encodePacked(to), amount);

        vm.prank(address(gateway));
        token.receiveMessage(receiveId, sender, payload);
        ++calls;
    }
}

contract TokenInvariantTest is Test {
    address internal constant OWNER = address(0xBEEF);
    uint256 internal constant REMOTE_CHAIN_ID = 2;

    Token internal token;
    MockUnderlying internal underlying;
    MockGateway internal gateway;
    TokenInvariantHandler internal handler;

    function setUp() public {
        token = new Token(address(0), abi.encode(OWNER, "Token", "TKN", address(0)));
        underlying = new MockUnderlying();
        gateway = new MockGateway();
        underlying.mint(address(token), 1_000 ether);
        underlying.mint(address(0xA11CE), 1_000 ether);
        underlying.mint(address(0xB0B), 1_000 ether);
        underlying.mint(address(0xCA01), 1_000 ether);

        vm.startPrank(OWNER);
        token.addMargin(underlying, 3);
        token.addChain(address(gateway), REMOTE_CHAIN_ID);
        vm.stopPrank();

        handler = new TokenInvariantHandler(token, underlying, gateway);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = TokenInvariantHandler.actTransfer.selector;
        selectors[1] = TokenInvariantHandler.actTransferFrom.selector;
        selectors[2] = TokenInvariantHandler.actDeposit.selector;
        selectors[3] = TokenInvariantHandler.actWithdraw.selector;
        selectors[4] = TokenInvariantHandler.actWithdrawApprove.selector;
        selectors[5] = TokenInvariantHandler.actCrosschainSend.selector;
        selectors[6] = TokenInvariantHandler.actCrosschainReceive.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function invariant_totalSupplyEqualsTrackedBalances() public view {
        uint256 trackedBalances = token.balanceOf(OWNER) + token.balanceOf(address(0xA11CE))
            + token.balanceOf(address(0xB0B)) + token.balanceOf(address(0xCA01));
        assertEq(trackedBalances, token.totalSupply());
    }

    function invariant_ownerIsStable() public view {
        assertEq(token.owner(), OWNER);
    }
}
