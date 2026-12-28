// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20}    from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Minimal Uniswap V3 SwapRouter02 mock with a fixed price and no fees.
///         `setRate(tokenIn, tokenOut, rateNumerator, rateDenominator)` sets a
///         static price. Amount out = amountIn * num / denom.
contract MockUniswapV3Router {
    using SafeERC20 for IERC20;

    struct Rate { uint256 num; uint256 denom; }
    mapping(address => mapping(address => Rate)) public rates;

    function setRate(address tokenIn, address tokenOut, uint256 num, uint256 denom) external {
        rates[tokenIn][tokenOut] = Rate(num, denom);
    }

    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(ExactInputSingleParams calldata p)
        external
        returns (uint256 amountOut)
    {
        Rate memory r = rates[p.tokenIn][p.tokenOut];
        require(r.denom != 0, "no rate");
        amountOut = (p.amountIn * r.num) / r.denom;
        require(amountOut >= p.amountOutMinimum, "slippage");
        IERC20(p.tokenIn).safeTransferFrom(msg.sender, address(this), p.amountIn);
        IERC20(p.tokenOut).safeTransfer(p.recipient, amountOut);
    }

    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    /// @notice Only decodes single-hop paths for the mock: first 20 bytes tokenIn,
    ///         next 3 bytes fee, next 20 bytes tokenOut.
    function exactInput(ExactInputParams calldata p)
        external
        returns (uint256 amountOut)
    {
        require(p.path.length == 43, "mock: only single-hop");
        // Alias to a top-level calldata bytes reference so that .offset works
        // in inline assembly (Solidity 0.8.24 doesn't expose .offset on nested
        // struct-calldata field accesses directly).
        bytes calldata path = p.path;
        address tokenIn;
        address tokenOut;
        // solhint-disable-next-line no-inline-assembly
        assembly {
            tokenIn  := shr(96, calldataload(path.offset))
            tokenOut := shr(96, calldataload(add(path.offset, 23)))
        }
        Rate memory r = rates[tokenIn][tokenOut];
        require(r.denom != 0, "no rate");
        amountOut = (p.amountIn * r.num) / r.denom;
        require(amountOut >= p.amountOutMinimum, "slippage");
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), p.amountIn);
        IERC20(tokenOut).safeTransfer(p.recipient, amountOut);
    }
}
