// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

/// @notice Capability bits granted to explicitly registered modules.
library ModuleCapabilities {
    uint256 internal constant POSITION_MANAGER = 1 << 0;
    uint256 internal constant MINT_BURN = 1 << 1;
}

interface IModule {
    function moduleCapabilities() external view returns (uint256);
}
