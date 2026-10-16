// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IAuthorityModule, IAuthorityClaimable} from "../interfaces/IAuthorityModule.sol";

/// @notice Multi-tenant role authority: each core gets an admin who manages a set of
///         authorized operators. Bootstrap data is abi.encode(admin, operators[]), so a
///         core can start on a richer authority than a single owner directly from its
///         constructor (or switch to one via setAuthority).
contract RoleAuthority is IAuthorityModule, IAuthorityClaimable {
    event CoreClaimed(address indexed core, address indexed admin);
    event OperatorSet(address indexed core, address indexed operator, bool authorized);
    event AdminTransferred(address indexed core, address indexed previous, address indexed next);

    error InvalidAdmin();
    error CoreAlreadyClaimed(address core);
    error NotAdmin(address core, address caller);

    mapping(address core => address admin) public adminOf;
    mapping(address core => mapping(address operator => bool)) public isOperator;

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

    function transferAdmin(address core, address next) external {
        if (msg.sender != adminOf[core]) revert NotAdmin(core, msg.sender);
        if (next == address(0)) revert InvalidAdmin();
        emit AdminTransferred(core, msg.sender, next);
        adminOf[core] = next;
    }
}
