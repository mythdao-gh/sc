// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {IAuthorityModule, IAuthorityClaimable} from "../interfaces/IAuthorityModule.sol";

/// @notice Multi-tenant role authority: each core gets an admin who manages a set of
///         authorized operators. Bootstrap data is abi.encode(admin, operators[]), so a
///         core can start on a richer authority than a single owner directly from its
///         constructor (or switch to one via setAuthority).
contract RoleAuthority is IAuthorityModule, IAuthorityClaimable {
    using SafeERC20 for IERC20;

    event CoreClaimed(address indexed core, address indexed admin);
    event OperatorSet(address indexed core, address indexed operator, bool authorized);
    event AdminTransferred(address indexed core, address indexed previous, address indexed next);

    event FeeSplitSet(address indexed core, address[] recipients, uint256[] sharesBps);
    event FeesDistributed(address indexed core, IERC20 indexed token, uint256 total);

    error InvalidAdmin();
    error InvalidSplit();
    error CoreAlreadyClaimed(address core);
    error NotAdmin(address core, address caller);

    mapping(address core => address admin) public adminOf;
    mapping(address core => mapping(address operator => bool)) public isOperator;
    /// @dev Fee split per core: recipients plus their shares in basis points.
    mapping(address core => address[]) public feeRecipientsOf;
    mapping(address core => uint256[]) public feeSharesBpsOf;

    /// @dev Fees accumulate here and are split across the configured recipients by
    ///      distribute(). Until a split is configured, fees stay with the authority.
    function feeRecipient(address) external view returns (address) {
        return address(this);
    }

    function isAuthorized(address core, address caller, bytes4, bytes calldata) external view returns (bool) {
        return caller == adminOf[core] || isOperator[core][caller];
    }

    /// @dev First write wins, keyed by msg.sender (the core), so a deterministic address
    ///      can never be front-run. Data: abi.encode(admin, operators[]).
    function claim(bytes calldata data) external {
        if (adminOf[msg.sender] != address(0)) revert CoreAlreadyClaimed(msg.sender);
        (address admin, address[] memory operators) = abi.decode(data, (address, address[]));
        if (admin == address(0)) revert InvalidAdmin();
        adminOf[msg.sender] = admin;
        for (uint256 i = 0; i < operators.length; ++i) {
            isOperator[msg.sender][operators[i]] = true;
            emit OperatorSet(msg.sender, operators[i], true);
        }
        emit CoreClaimed(msg.sender, admin);
    }

    function setOperator(address core, address operator, bool authorized) external {
        if (msg.sender != adminOf[core]) revert NotAdmin(core, msg.sender);
        isOperator[core][operator] = authorized;
        emit OperatorSet(core, operator, authorized);
    }

    /// @notice Set the fee split for a core (admin only). Shares are basis points and
    ///         must sum to 10000.
    function setFeeSplit(address core, address[] calldata recipients, uint256[] calldata sharesBps) external {
        if (msg.sender != adminOf[core]) revert NotAdmin(core, msg.sender);
        if (recipients.length != sharesBps.length || recipients.length == 0) revert InvalidSplit();
        uint256 total;
        for (uint256 i = 0; i < sharesBps.length; ++i) {
            if (recipients[i] == address(0)) revert InvalidSplit();
            total += sharesBps[i];
        }
        if (total != 10_000) revert InvalidSplit();
        feeRecipientsOf[core] = recipients;
        feeSharesBpsOf[core] = sharesBps;
        emit FeeSplitSet(core, recipients, sharesBps);
    }

    /// @notice Pay out the authority's `token` balance for `core` per the configured
    ///         split. Anyone may poke it; the split is admin-controlled.
    function distribute(address core, IERC20 token) external {
        address[] memory recipients = feeRecipientsOf[core];
        uint256[] memory shares = feeSharesBpsOf[core];
        if (recipients.length == 0) revert InvalidSplit();
        uint256 balance = token.balanceOf(address(this));
        if (balance == 0) return;
        uint256 paid;
        for (uint256 i = 0; i < recipients.length; ++i) {
            // The last recipient gets the remainder so no dust is stranded.
            uint256 amount = i == recipients.length - 1 ? balance - paid : balance * shares[i] / 10_000;
            paid += amount;
            if (amount > 0) token.safeTransfer(recipients[i], amount);
        }
        emit FeesDistributed(core, token, balance);
    }

    function transferAdmin(address core, address next) external {
        if (msg.sender != adminOf[core]) revert NotAdmin(core, msg.sender);
        if (next == address(0)) revert InvalidAdmin();
        emit AdminTransferred(core, msg.sender, next);
        adminOf[core] = next;
    }
}
