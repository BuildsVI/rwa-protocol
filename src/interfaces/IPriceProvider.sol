// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @notice Generic spot-price provider. All prices are USD, 1e18.
interface IPriceProvider {
    function priceUsd(address token) external view returns (uint256);
}
