// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {MockUnderlying} from "./MockUnderlying.sol";

contract ShortTransferToken is MockUnderlying {
    uint256 public shortfall;

    function setShortfall(uint256 amount) external {
        shortfall = amount;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        uint256 actual = value > shortfall ? value - shortfall : 0;
        return super.transfer(to, actual);
    }
}
