// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IUniswapV3Router}  from "../../src/interfaces/external/IUniswapV3Router.sol";

/// @notice ABI-compatible Uniswap V3 **SwapRouter02** mock used by tests that
///         go through `IUniswapV3Router`. Because it implements the interface
///         directly, it structurally cannot drift from it — which is the whole
///         point: an earlier revision of this mock hand-rolled a struct with a
///         `deadline` field to match a then-incorrect interface, so the test
///         suite validated the protocol against an ABI no deployed router has.
///
///         Prices are set with `setRate(tokenIn, tokenOut, num, denom)` and
///         `amountOut = amountIn * num / denom`.
contract MockSwapRouter is IUniswapV3Router {
    using SafeERC20 for IERC20;

    struct Rate { uint256 num; uint256 denom; }
    mapping(address => mapping(address => Rate)) public rates;

    function setRate(address tokenIn, address tokenOut, uint256 num, uint256 denom) external {
        rates[tokenIn][tokenOut] = Rate(num, denom);
    }

    function exactInputSingle(ExactInputSingleParams calldata p)
        external
        payable
        override
        returns (uint256 amountOut)
    {
        Rate memory r = rates[p.tokenIn][p.tokenOut];
        require(r.denom != 0, "MockSwapRouter: no rate");
        amountOut = (p.amountIn * r.num) / r.denom;
        require(amountOut >= p.amountOutMinimum, "MockSwapRouter: slippage");
        IERC20(p.tokenIn).safeTransferFrom(msg.sender, address(this), p.amountIn);
        IERC20(p.tokenOut).safeTransfer(p.recipient, amountOut);
    }

    /// @dev Only decodes single-hop paths: 20 bytes tokenIn | 3 bytes fee | 20 bytes tokenOut.
    function exactInput(ExactInputParams calldata p)
        external
        payable
        override
        returns (uint256 amountOut)
    {
        bytes calldata path = p.path;
        require(path.length == 43, "MockSwapRouter: only single-hop");
        address tokenIn;
        address tokenOut;
        // solhint-disable-next-line no-inline-assembly
        assembly {
            tokenIn  := shr(96, calldataload(path.offset))
            tokenOut := shr(96, calldataload(add(path.offset, 23)))
        }
        Rate memory r = rates[tokenIn][tokenOut];
        require(r.denom != 0, "MockSwapRouter: no rate");
        amountOut = (p.amountIn * r.num) / r.denom;
        require(amountOut >= p.amountOutMinimum, "MockSwapRouter: slippage");
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), p.amountIn);
        IERC20(tokenOut).safeTransfer(p.recipient, amountOut);
    }
}
