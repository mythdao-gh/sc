// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFeeRelay} from "../interfaces/IFeeRelay.sol";

/// @dev Minimal Uniswap V3 SwapRouter surface.
interface ISwapRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(ExactInputSingleParams memory params) external payable returns (uint256 amountOut);
}

/// @notice Fee relay that swaps collected fees into the stake/payout token through a
///         Uniswap V3 pool, for governance setups whose stakers are paid in the stake
///         token rather than the fee token. Shared and stateless: one deployment serves
///         every authority. The pool fee tier is per-call, so each core picks its pool.
contract UniswapFeeRelay is IFeeRelay {
    using SafeERC20 for IERC20;

    error InvalidAddress();

    ISwapRouter public immutable router;
    uint24 public immutable poolFee;

    constructor(ISwapRouter router_, uint24 poolFee_) {
        if (address(router_) == address(0)) revert InvalidAddress();
        router = router_;
        poolFee = poolFee_;
    }

    function relay(IERC20 feeToken, IERC20 payoutToken, uint256 amount, uint256 minAmountOut)
        external
        returns (uint256 payout)
    {
        // The authority transferred the fees to this relay before calling.
        feeToken.forceApprove(address(router), amount);
        payout = router.exactInputSingle(
            ISwapRouter.ExactInputSingleParams({
                tokenIn: address(feeToken),
                tokenOut: address(payoutToken),
                fee: poolFee,
                recipient: msg.sender,
                amountIn: amount,
                amountOutMinimum: minAmountOut,
                sqrtPriceLimitX96: 0
            })
        );
        feeToken.forceApprove(address(router), 0);
    }
}
