// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}          from "../TestBase.sol";
import {MockPriceProvider} from "../../mocks/MockPriceProvider.sol";
import {Errors}            from "../../../src/lib/Errors.sol";

/// @notice PegController: rate limit, dynamic cap, hysteresis, atPar levers,
///                        redemption premium, breaker freeze.
contract PegControllerTest is TestBase {
    MockPriceProvider internal usdrPx;
    MockPriceProvider internal rwaxPx;

    function setUp() public override {
        super.setUp();
        // Provide USDR/RWAX price providers so peg deviation is deterministic.
        usdrPx = new MockPriceProvider();
        rwaxPx = new MockPriceProvider();
        usdrPx.set(address(usdr), 1e18);
        rwaxPx.set(address(rwax), 1e18);

        vm.startPrank(gov);
        oracle.setUsdrProvider(address(usdrPx));
        oracle.setRwaxProvider(address(rwaxPx));
        vm.stopPrank();

        // Give USDR some supply so Buffer.monthsOfCoverX100 has real numbers.
        primaryMint(alice, 1_000_000e6);
    }

    function test_PokeRateLimited() public {
        advancePegEpoch();
        peg.poke();
        // Second poke same epoch → RateLimitHit.
        vm.expectRevert(Errors.RateLimitHit.selector);
        peg.poke();
    }

    function test_PokeAdjustsTargetOnUnderPeg() public {
        // Ensure the dynamic cap is comfortably above the initial 700 bps
        // so a raise is not clamped downward on the first poke.
        vm.prank(gov);
        peg.setExpectedBaseYieldBps(1_500); // 15% base yield -> cap ~= 1500+

        // USDR trading at $0.998 -> -20 bps.
        usdrPx.set(address(usdr), 0.998e18);
        advancePegEpoch();
        uint16 before = peg.targetDividendBps();
        peg.poke();
        uint16 after1 = peg.targetDividendBps();
        assertGt(after1, before, "raised dividend");
    }

    function test_PokeAdjustsTargetOnOverPeg() public {
        // USDR at $1.002 → +20 bps.
        usdrPx.set(address(usdr), 1.002e18);
        advancePegEpoch();
        uint16 before = peg.targetDividendBps();
        peg.poke();
        assertLt(peg.targetDividendBps(), before, "lowered dividend");
    }

    function test_DynamicCapClampsTarget() public {
        // Set base yield low → target should get clamped to cap when raised.
        vm.prank(gov);
        peg.setExpectedBaseYieldBps(100); // 1%

        usdrPx.set(address(usdr), 0.99e18); // heavy under-peg → wants big raise
        advancePegEpoch();
        peg.poke();
        // Cap = base(100) + bufferBonus(0 since buffer empty) = 100.
        assertLe(peg.targetDividendBps(), peg.dynamicCapBps(), "target <= cap");
        assertLe(peg.dynamicCapBps(), 200, "cap ~ 100 base");
    }

    function test_AtParLeversArmOnDeepDeviation() public {
        // Deep under-peg: -60 bps < -50 threshold.
        usdrPx.set(address(usdr), 0.994e18);
        advancePegEpoch();
        peg.poke();
        assertTrue(peg.atParMintOpen(), "mint window armed");
        assertFalse(peg.atParRedeemOpen(), "redeem window closed");
        assertEq(peg.redemptionPremiumBps(), 25, "premium armed");
    }

    function test_AtParRedeemArmsOnDeepPremium() public {
        // Deep over-peg: +60 bps > +50 threshold.
        usdrPx.set(address(usdr), 1.006e18);
        advancePegEpoch();
        peg.poke();
        assertFalse(peg.atParMintOpen(), "mint closed");
        assertTrue(peg.atParRedeemOpen(), "redeem armed");
    }

    function test_PokeRevertsUnderBreaker() public {
        usdgFeed.setAnswer(0.9e8); // depeg
        advancePegEpoch();
        // usdgFeed answer restored by refreshFeeds inside advancePegEpoch, so set again.
        usdgFeed.setAnswer(0.9e8);
        vm.expectRevert(); // CircuitBreakerTripped("USDG_DEPEG")
        peg.poke();
    }

    function test_SetStepBpsCap() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        peg.setStepBps(201);
    }

    function test_HysteresisValidation() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        peg.setHysteresis(int16(1), int16(-1), int16(0)); // lower > 0 → invalid
    }

    /// @notice Patch B: `poke()` must revert `PokeDisabled` when the global
    ///         kill switch is off, even if the epoch, feed, and oracle are healthy.
    function test_PokeRevertsWhenDisabled() public {
        vm.prank(gov);
        peg.setPokeEnabled(false);

        advancePegEpoch();
        vm.expectRevert(Errors.PokeDisabled.selector);
        peg.poke();

        // Re-enable → poke works again.
        vm.prank(gov);
        peg.setPokeEnabled(true);
        peg.poke(); // should not revert
    }

    function test_SetPokeEnabledOnlyGovernor() public {
        vm.expectRevert();
        peg.setPokeEnabled(false);
    }
}
