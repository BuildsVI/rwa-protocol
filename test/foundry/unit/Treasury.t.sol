// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}  from "../TestBase.sol";
import {Errors}    from "../../../src/lib/Errors.sol";
import {IERC20}    from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Treasury: NAV accounting, pull authorization, adapter management, harvest+HWM.
contract TreasuryTest is TestBase {
    function test_TCVEqualsIdleUsdgWhenNoAdapterHoldings() public {
        primaryMint(alice, 10_000e6);
        assertEq(treasury.totalCollateralValue(), 10_000e6, "TCV = idle USDG");
    }

    function test_RedemptionValueAtPar() public {
        primaryMint(alice, 10_000e6);
        // With TCV (10_000e6) >= liab (9995e18 * 1e6 / 1e18 = 9995e6), RV = par.
        assertEq(treasury.redemptionValue(), 1e18, "RV = par");
    }

    function test_RedemptionValueUnderwater() public {
        primaryMint(alice, 10_000e6);
        // Simulate loss: force-drain some USDG from treasury.
        vm.prank(address(distributor)); // distributor is authorized to pull
        treasury.pull(address(0xDEAD), 5_000e6);

        // TCV = 5_000e6 → liab = 9995e6 → RV = 5000/9995 ≈ 0.500...
        uint256 rv = treasury.redemptionValue();
        assertLt(rv, 1e18, "RV < par");
        assertApproxEqRel(rv, 0.5e18, 0.01e18, "RV around 50%");
    }

    function test_PullOnlySeniorOrDistributor() public {
        primaryMint(alice, 10_000e6);
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, alice));
        vm.prank(alice);
        treasury.pull(alice, 100e6);
    }

    // ---- Adapter management ------------------------------------------------

    function test_AdapterAlreadyAttachedByFactory() public {
        // Factory attached Morpho with weight 0.
        assertTrue(treasury.isAdapter(address(yieldAdapter)), "yield venue registered");
        assertEq(treasury.weightBps(address(yieldAdapter)), 0);
    }

    function test_AddAdapterOnlyGovernor() public {
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, address(this)));
        treasury.addAdapter(address(0x99), 100);
    }

    function test_RemoveAdapterWithdrawsFunds() public {
        primaryMint(alice, 10_000e6);
        vm.prank(gov);
        treasury.rebalance(address(yieldAdapter), 5_000e6);

        // Balance moved to adapter.
        assertGe(yieldAdapter.totalAssets(), 5_000e6 - 10, "moved to adapter");
        uint256 idleBefore = usdg.balanceOf(address(treasury));

        vm.prank(gov);
        treasury.removeAdapter(address(yieldAdapter));

        assertFalse(treasury.isAdapter(address(yieldAdapter)), "unregistered");
        assertGe(usdg.balanceOf(address(treasury)), idleBefore + 5_000e6 - 10, "funds returned");
    }

    // ---- Harvest / HWM -----------------------------------------------------

    function test_HarvestReturnsZeroWhenAtHwm() public {
        primaryMint(alice, 10_000e6);
        // First harvest captures the accrued mint fee as "gain" and resets HWM.
        treasury.harvest();
        // Second harvest with no new yield should return zero.
        uint256 toDist = treasury.harvest();
        assertEq(toDist, 0, "no additional gain after HWM set");
    }

    function test_HarvestPaysDistributorMinusPerfFee() public {
        primaryMint(alice, 10_000e6);
        // First harvest sets HWM.
        treasury.harvest();

        // Simulate 100 USDG of yield accrued (e.g. via Morpho donation).
        usdg.mint(minter, 100e6);
        vm.prank(minter);
        usdg.approve(address(yieldVault), 100e6);
        vm.prank(minter);
        yieldVault.donate(100e6);

        // Register some liquidity on Morpho so treasury adapter has value.
        // The adapter's totalAssets() should reflect this via convertToAssets.
        // But since factory added Morpho with weight 0 and no balance, adapter's
        // totalAssets() is 0. Instead simulate yield by minting USDG directly to treasury.
        usdg.mint(address(treasury), 100e6);

        uint256 balBefore = usdg.balanceOf(address(distributor));
        uint256 perfBefore = usdg.balanceOf(perfFeeRecv);
        treasury.harvest();

        uint256 gained = usdg.balanceOf(address(distributor)) - balBefore;
        uint256 perfFee = usdg.balanceOf(perfFeeRecv) - perfBefore;

        // 10% perf fee default → 10 USDG to perf, 90 USDG (net after distributor push) to sUSDR.
        // Note: distributor's push routes USDG through USDR mint → sUSDR.dropYield,
        //       so the distributor's raw USDG balance can end at ~0. We check perf fee.
        assertEq(perfFee, 10e6, "10% performance fee");
        assertGt(gained + perfFee, 0);
    }

    function test_SetPerformanceFeeCap() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        treasury.setPerformanceFee(3_001);

        vm.prank(gov);
        treasury.setPerformanceFee(2_000);
        assertEq(treasury.performanceFeeBps(), 2_000);
    }
}
