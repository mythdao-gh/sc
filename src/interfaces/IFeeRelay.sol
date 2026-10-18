// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

/// @notice Fee relay submodule for governance authorities: decides how collected fees
///         (in the core's token) become the stake-weighted payout token. Simple
///         setups use the fee token directly (DirectFeeRelay); complex setups route
///         through Uniswap into the stake token (UniswapFeeRelay). The authority holds
///         the fee tokens before the call; the relay must return the payout token to
///         the caller (the authority) by the end of it.
interface IFeeRelay {
    /// @param feeToken the token the fees were collected in (the core's token)
    /// @param payoutToken the token stakers are paid in
    /// @param amount the fee amount the authority transferred to the relay
    /// @param minAmountOut slippage floor for swaps (0 for direct relays)
    /// @return payout the amount of payoutToken delivered to the caller
    function relay(IERC20 feeToken, IERC20 payoutToken, uint256 amount, uint256 minAmountOut)
        external
        returns (uint256 payout);
}
