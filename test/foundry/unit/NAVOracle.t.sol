// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}          from "../TestBase.sol";
import {MockPriceProvider} from "../../mocks/MockPriceProvider.sol";
import {Errors}            from "../../../src/lib/Errors.sol";

/// @notice NAVOracle: healthy path, USDG depeg, stale feed, RV floor,
///                    optional stock basket flag.
contract NAVOracleTest is TestBase {
    function test_HealthyPassesByDefault() public {
        // Should not revert with fresh USDG feed and RV=1.
        primaryMint(alice, 10_000e6);
        oracle.assertHealthy();
    }

    function test_TripsOnUsdgDepeg() public {
        // Below lower band (100 bps).
        usdgFeed.setAnswer(0.98e8); // -2%
        vm.expectRevert(); // CircuitBreakerTripped("USDG_DEPEG")
        oracle.assertHealthy();
    }

    function test_TripsOnUsdgPumpAboveBand() public {
        usdgFeed.setAnswer(1.02e8); // +2%
        vm.expectRevert();
        oracle.assertHealthy();
    }

    function test_TripsOnStaleFeed() public {
        // Warp so we can safely subtract 25h from block.timestamp.
        vm.warp(30 hours);
        // Force stale.
        usdgFeed.setUpdatedAt(block.timestamp - 25 hours);
        vm.expectRevert(); // StaleOracle
        oracle.usdgUsd();
    }

    function test_TripsOnRVBelowFloor() public {
        // Cause RV to drop below floor (5% by default).
        primaryMint(alice, 10_000e6);
        vm.prank(address(distributor));
        treasury.pull(address(0xDEAD), 9_500e6); // leave ~500e6 vs 9995e6 liab
        vm.expectRevert(); // CircuitBreakerTripped("RV_BELOW_BAND")
        oracle.assertHealthy();
    }

    function test_NavFallsBackToJuniorNavWhenNoTwap() public {
        // No RWAX provider set → rwaxUsd() returns rwaxNAV()
        primaryMint(alice, 10_000e6);
        // JuniorNAV = TCV - liab = 10_000e6 - 9995e6 = 5e6 USDG = 5e18 USD spread across supply.
        uint256 nav = oracle.rwaxNAV();
        // rwaxSupply = 1_000_000e18 → NAV/RWAX tiny but positive.
        assertGt(nav, 0);
        assertEq(oracle.rwaxUsd(), nav, "no TWAP -> falls back to NAV");
    }

    function test_SetHeartbeatGovernorOnly() public {
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, address(this)));
        oracle.setUsdgUsdHeartbeat(1 hours);
        vm.prank(gov);
        oracle.setUsdgUsdHeartbeat(1 hours);
        assertEq(oracle.usdgUsdHeartbeat(), 1 hours);
    }

    function test_SetUsdgBandHardCeiling() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        oracle.setUsdgBandBps(501); // >5% hard ceiling
    }
}
