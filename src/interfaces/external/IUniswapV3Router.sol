// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title  IUniswapV3Router
/// @notice Minimal Uniswap V3 **SwapRouter02** surface used by the RWA protocol
///         (StockBasketAdapter, RWAXZapper, USDRZapper, JuniorATM).
///
/// @dev    IMPORTANT — this is the SwapRouter02 shape, which has **no
///         `deadline` field**. The original Uniswap V3 `SwapRouter` (v1) put a
///         `uint256 deadline` between `recipient` and `amountIn`; SwapRouter02
///         dropped it in favour of the `Multicall` deadline wrapper.
///
///         The two are NOT interchangeable. The struct is ABI-encoded inline,
///         so an extra field shifts every subsequent word AND changes the
///         function selector:
///
///           exactInputSingle((address,address,uint24,address,uint256,uint256,uint160))
///             = 0x04e45aaf   ← SwapRouter02 (this file)
///           exactInputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))
///             = 0x414bf389   ← SwapRouter v1
///
///         Robinhood Chain deploys **SwapRouter02** at
///         `0xcaf681a66d020601342297493863e78c959e5cb2`. Its bytecode contains
///         `0x04e45aaf`/`0xb858183f` and does NOT contain `0x414bf389`/
///         `0xc04b8d59`, so using the v1 shape makes every protocol swap
///         revert. Verified on-chain against the deployed router.
///
///         Callers that need deadline protection should pass a tight
///         `amountOutMinimum` and/or wrap the call in `Multicall(deadline,...)`.
interface IUniswapV3Router {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24  fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    struct ExactInputParams {
        bytes   path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    function exactInputSingle(ExactInputSingleParams calldata params)
        external
        payable
        returns (uint256 amountOut);

    function exactInput(ExactInputParams calldata params)
        external
        payable
        returns (uint256 amountOut);
}
