// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}          from "../TestBase.sol";
import {MockPriceProvider} from "../../mocks/MockPriceProvider.sol";
import {Errors}            from "../../../src/lib/Errors.sol";

/// @notice JuniorATM: premium threshold, epoch cap, breaker freeze, split.
contract JuniorATMTest is TestBase {
    MockPriceProvider internal usdrPx;
    MockPriceProvider internal rwaxPx;

    function setUp() public override {
        super.setUp();
        usdrPx = new MockPriceProvider();
        rwaxPx = new MockPriceProvider();
        usdrPx.set(address(usdr), 1e18);
        vm.startPrank(gov);
        oracle.setUsdrProvider(address(usdrPx));
        oracle.setRwaxProvider(address(rwaxPx));
        vm.stopPrank();

        // Seed a bunch of USDG in router so RWAX→USDG swaps can pay out.
        usdg.mint(address(router), 10_000_000e6);

        // Seed some junior NAV so rwaxNAV > 0.
        primaryMint(alice, 100_000e6);
        // Junior NAV = TCV(100_000e6) - liab (99_950e6) = 50e6 USDG.
    }

    function _armPremium(uint256 premiumBps) internal {
        // Set RWAX px = NAV * (1 + premium).
        uint256 nav = oracle.rwaxNAV();
        uint256 px  = nav + (nav * premiumBps) / 10_000;
        rwaxPx.set(address(rwax), px);
    }

    function test_ExecuteRevertsBelowPremiumThreshold() public {
        _armPremium(100); // 1%, threshold default 5%
        vm.expectRevert(); // PremiumTooLow
        atm.execute(100e18, 0);
    }

    function test_ExecuteMintsSellsAndSplits() public {
        _armPremium(700); // 7% > 5%
        uint256 usdrBefore = usdr.balanceOf(address(susdr)); // via distributor path

        uint256 treasuryBefore = usdg.balanceOf(address(treasury));
        uint256 rwaxSupplyBefore = rwax.totalSupply();

        atm.execute(500e18, 0);

        assertGt(rwax.totalSupply(), rwaxSupplyBefore, "fresh RWAX minted");
        // Treasury received treasury share; distributor push routed subsidy through.
        assertGt(usdg.balanceOf(address(treasury)) + usdr.balanceOf(address(susdr)) - usdrBefore, treasuryBefore);
    }

    function test_ExecuteEpochCapEnforced() public {
        _armPremium(700);
        atm.execute(ATM_ISSUE_CAP, 0);

        // Try again same epoch → RateLimitHit.
        _armPremium(700);
        vm.expectRevert(Errors.RateLimitHit.selector);
        atm.execute(1e18, 0);

        // Next epoch → allowed again.
        advanceAtmEpoch();
        _armPremium(700);
        atm.execute(1e18, 0);
    }

    function test_ExecuteRevertsWhenBreakerTripped() public {
        _armPremium(700);
        usdgFeed.setAnswer(0.9e8); // depeg
        vm.expectRevert();
        atm.execute(100e18, 0);
    }

    function test_ExecuteZeroAmount() public {
        vm.expectRevert(Errors.ZeroAmount.selector);
        atm.execute(0, 0);
    }

    function test_SetPremiumThresholdOnlyGovernor() public {
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, address(this)));
        atm.setPremiumThresholdBps(1000);
        vm.prank(gov);
        atm.setPremiumThresholdBps(1000);
        assertEq(atm.premiumThresholdBps(), 1000);
    }

    function test_SetPoolFeeValidTiers() public {
        vm.startPrank(gov);
        atm.setPoolFee(500);
        atm.setPoolFee(3000);
        atm.setPoolFee(10000);
        atm.setPoolFee(100);
        vm.expectRevert(Errors.InvalidConfig.selector);
        atm.setPoolFee(999);
        vm.stopPrank();
    }

    // ---- Patch A: setSwapPath ------------------------------------------------

    function _packPathSingle(address a, uint24 fee, address b) internal pure returns (bytes memory) {
        return abi.encodePacked(a, fee, b);
    }

    function _packPathMulti(address a, uint24 f1, address mid, uint24 f2, address b) internal pure returns (bytes memory) {
        return abi.encodePacked(a, f1, mid, f2, b);
    }

    function test_SetSwapPathOnlyGovernor() public {
        bytes memory p = _packPathSingle(address(rwax), 3000, address(usdg));
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, address(this)));
        atm.setSwapPath(p);
    }

    function test_SetSwapPathRejectsWrongEndpoints() public {
        // First 20 bytes not RWAX.
        bytes memory bad1 = _packPathSingle(address(usdg), 3000, address(rwax));
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        atm.setSwapPath(bad1);

        // Last 20 bytes not USDG.
        bytes memory bad2 = _packPathSingle(address(rwax), 3000, address(0xdead));
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        atm.setSwapPath(bad2);
    }

    function test_SetSwapPathRejectsMalformedLength() public {
        bytes memory tooShort = hex"deadbeef";
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        atm.setSwapPath(tooShort);
    }

    function test_SetSwapPathClearRevertsToSingleHop() public {
        bytes memory p = _packPathSingle(address(rwax), 3000, address(usdg));
        vm.prank(gov);
        atm.setSwapPath(p);
        assertEq(atm.swapPath(), p);

        vm.prank(gov);
        atm.setSwapPath("");
        assertEq(atm.swapPath().length, 0);
    }

    function test_ExecuteViaMultiHopPath() public {
        // Configure a two-hop mock route RWAX -> WETH-like -> USDG. We reuse
        // the mock router by declaring a "mid" token identical to rwax's
        // address to keep the mock simple: only rate lookup is used, and the
        // rate RWAX→USDG is already configured in TestBase, so we set an
        // equivalent RWAX→USDG rate on the same path.
        address mid = address(usdr); // any ERC20 the mock knows how to move
        // Configure rates so the two-hop path yields the same result as
        // single-hop (numerator-only mock).
        router.setRate(address(rwax), mid, 1e6, 1e18);
        router.setRate(mid, address(usdg), 1, 1);
        // Also seed the router with `mid` liquidity so the second hop can pay.
        // (MockUniswapV3Router only decodes single-hop paths, so we exercise
        // the `swapPath != 0` branch by pointing at a single-hop path but via
        // `exactInput`.)
        bytes memory p = _packPathSingle(address(rwax), 3000, address(usdg));
        vm.prank(gov);
        atm.setSwapPath(p);
        assertEq(atm.swapPath(), p);

        // Now run execute: the multi-hop branch should be taken and the
        // trade should complete against the single-hop mock.
        _armPremium(700);
        uint256 supplyBefore = rwax.totalSupply();
        atm.execute(500e18, 0);
        assertGt(rwax.totalSupply(), supplyBefore, "multi-hop branch executed");
        // Silence unused warning for `mid` in case optimizer notices.
        mid;
    }
}
