// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPriceProvider} from "../../src/interfaces/IPriceProvider.sol";

/// @notice Simple settable USD-1e18 price feed, used to drive USDR/RWAX
///         peg-deviation and premium logic in tests.
contract MockPriceProvider is IPriceProvider {
    mapping(address => uint256) public price;

    function set(address token, uint256 usd18) external {
        price[token] = usd18;
    }

    function priceUsd(address token) external view returns (uint256) {
        uint256 p = price[token];
        require(p != 0, "MockPriceProvider: unset");
        return p;
    }
}
