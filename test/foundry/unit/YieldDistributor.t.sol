// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase} from "../TestBase.sol";
import {Errors}   from "../../../src/lib/Errors.sol";

/// @notice YieldDistributor: push → cap → mint USDR → dropYield.
///         Also: circuit breaker spill, cap-hit spill, year rollover.
contract YieldDistributorTest is TestBase {
    function _makeSupply(uint256 usdgIn) internal {
        primaryMint(alice, usdgIn);
    }

    function test_PushHappyPathMintsAndDropsYield() public {
        _makeSupply(1_000_000e6); // large supply so cap doesn't bite hard
        usdg.mint(address(this), 500e6);
        usdg.approve(address(distributor), 500e6);

        uint256 dropBefore = usdr.balanceOf(address(susdr));
        distributor.push(500e6);
        uint256 dropAfter  = usdr.balanceOf(address(susdr));

        // 5 bps mint fee → sUSDR received ~ 499.75e18 USDR
        assertGt(dropAfter, dropBefore, "sUSDR received USDR");
        assertApproxEqAbs(dropAfter - dropBefore, 499.75e18, 1e15, "~500 USDR after 5 bps fee");
    }

    function test_PushSpillsToBufferWhenCapZero() public {
        _makeSupply(1_000_000e6);

        // Force cap = 0.
        vm.prank(gov);
        peg.setExpectedBaseYieldBps(0);
        // Warp epoch so poke isn't rate-limited.
        advancePegEpoch();
        peg.poke();
        assertEq(peg.dynamicCapBps(), 0, "cap zeroed");

        usdg.mint(address(this), 1_000e6);
        usdg.approve(address(distributor), 1_000e6);

        uint256 bufBefore = usdg.balanceOf(address(buffer));
        distributor.push(1_000e6);
        assertEq(usdg.balanceOf(address(buffer)) - bufBefore, 1_000e6, "all spilled to buffer");
    }

    function test_PushSpillsWhenCircuitBreakerTrips() public {
        _makeSupply(1_000_000e6);

        // Trip USDG_DEPEG.
        usdgFeed.setAnswer(0.9e8); // -10% depeg (band = 100 bps default)

        usdg.mint(address(this), 1_000e6);
        usdg.approve(address(distributor), 1_000e6);

        uint256 bufBefore = usdg.balanceOf(address(buffer));
        distributor.push(1_000e6);
        assertEq(usdg.balanceOf(address(buffer)) - bufBefore, 1_000e6, "spill under breaker");
    }

    function test_PushSpillsExcessOverCap() public {
        _makeSupply(100e6); // very small supply → annual cap tiny in absolute USDG
        refreshFeeds();

        // usdrSupply ≈ 99.95e18. capBps = 700 (initial). annual USDG cap = 99.95e18 * 700/10000
        // = 6.9965e18 → divided by 1e12 (USDG scale) ≈ 6.9965e6.
        // So a 100e6 push should distribute ~7e6 and spill ~93e6.
        usdg.mint(address(this), 100e6);
        usdg.approve(address(distributor), 100e6);

        uint256 bufBefore = usdg.balanceOf(address(buffer));
        distributor.push(100e6);
        uint256 spilled = usdg.balanceOf(address(buffer)) - bufBefore;
        assertGt(spilled, 90e6, "big spill");
        assertLt(spilled, 100e6, "some distributed");
    }

    function test_ZeroPushReverts() public {
        vm.expectRevert(Errors.ZeroAmount.selector);
        distributor.push(0);
    }

    function test_YearRolloverResetsPaid() public {
        _makeSupply(1_000_000e6);
        usdg.mint(address(this), 500e6);
        usdg.approve(address(distributor), 500e6);
        distributor.push(500e6);
        uint256 paid1 = distributor.paidThisYearUsdg();

        // Move past 1 year.
        vm.warp(block.timestamp + 366 days);
        refreshFeeds();

        usdg.mint(address(this), 500e6);
        usdg.approve(address(distributor), 500e6);
        distributor.push(500e6);
        // paidThisYearUsdg was reset then incremented by 500e6 (post-fee logic below cap).
        assertLe(distributor.paidThisYearUsdg(), paid1, "counter reset then re-added");
    }
}
