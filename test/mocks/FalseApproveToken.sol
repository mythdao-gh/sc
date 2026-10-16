// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";

/// @notice ERC-20 that rejects zero-value approvals but otherwise behaves normally.
/// Used to verify that Token.widthdrawApprove checks the allowance reset's return value.
contract FalseApproveToken is ERC20 {
    constructor() ERC20("Reject Zero Approve", "NO0") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function approve(address spender, uint256 value) public override returns (bool) {
        if (value == 0) return false;
        return super.approve(spender, value);
    }
}
