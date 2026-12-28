// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @notice Minimal pull-based swap interface. The JuniorATM transfers
///         `tokenIn` to the router before calling `swap`. Router pulls /
///         pre-approved per integration.
interface ISwapRouter {
    /// @return amountOut Amount of `tokenOut` actually delivered to `recipient`.
    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address recipient
    ) external returns (uint256 amountOut);
}
