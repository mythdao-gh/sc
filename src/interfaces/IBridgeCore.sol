// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {IAuthorityModule} from "./IAuthorityModule.sol";

/// @notice The surface a bridge module needs from the modular token core.
interface IBridgeCore {
    function authority() external view returns (IAuthorityModule);
    function moduleMint(address target, uint256 amount) external;
    function moduleBurn(address from, uint256 amount) external;
    function moduleBurnFrom(address from, uint256 amount) external;
}
