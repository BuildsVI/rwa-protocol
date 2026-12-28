// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase} from "../TestBase.sol";
import {Errors}   from "../../../src/lib/Errors.sol";
import {IERC20}   from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice sUSDR: ERC-4626 basics + cooldown ticket + linear yield vesting.
contract sUSDRTest is TestBase {
    function _seedUsdr(address who, uint256 usdgIn) internal returns (uint256 usdrOut) {
        usdrOut = primaryMint(who, usdgIn);
        vm.prank(who);
        usdr.approve(address(susdr), type(uint256).max);
    }

    function test_DepositMintsShares() public {
        _seedUsdr(alice, 10_000e6); // 9995e18 USDR
        uint256 depositAmt = 1_000e18;
        vm.prank(alice);
        uint256 shares = susdr.deposit(depositAmt, alice);
        // First depositor gets 1:1 shares.
        assertEq(shares, depositAmt, "1:1 first depositor");
        assertEq(susdr.balanceOf(alice), shares);
        assertEq(usdr.balanceOf(address(susdr)), depositAmt);
    }

    function test_CooldownBurnsSharesAndReleasesAfterPeriod() public {
        _seedUsdr(alice, 10_000e6);
        vm.prank(alice);
        susdr.deposit(1_000e18, alice);

        uint256 shares = susdr.balanceOf(alice);
        vm.prank(alice);
        uint256 ticketId = susdr.cooldown(shares);
        assertEq(susdr.balanceOf(alice), 0, "shares burned immediately");

        // Too early → revert.
        vm.expectRevert();
        vm.prank(alice);
        susdr.claim(ticketId, alice);

        // Warp past cooldown → claim.
        vm.warp(block.timestamp + COOLDOWN + 1);
        vm.prank(alice);
        uint256 assets = susdr.claim(ticketId, alice);
        assertEq(assets, 1_000e18, "1:1 claim (no yield yet)");
        assertEq(usdr.balanceOf(alice), 9_995e18 - 1_000e18 + 1_000e18);
    }

    function test_TicketNotOwnedReverts() public {
        _seedUsdr(alice, 10_000e6);
        vm.prank(alice);
        susdr.deposit(1_000e18, alice);
        uint256 shares = susdr.balanceOf(alice);
        vm.prank(alice);
        uint256 ticketId = susdr.cooldown(shares);

        vm.warp(block.timestamp + COOLDOWN + 1);
        vm.prank(bob);
        vm.expectRevert(Errors.TicketNotOwned.selector);
        susdr.claim(ticketId, bob);
    }

    function test_TicketDoubleClaimReverts() public {
        _seedUsdr(alice, 10_000e6);
        vm.prank(alice);
        susdr.deposit(1_000e18, alice);
        uint256 shares = susdr.balanceOf(alice);
        vm.prank(alice);
        uint256 ticketId = susdr.cooldown(shares);

        vm.warp(block.timestamp + COOLDOWN + 1);
        vm.startPrank(alice);
        susdr.claim(ticketId, alice);
        vm.expectRevert(Errors.TicketAlreadyClaimed.selector);
        susdr.claim(ticketId, alice);
        vm.stopPrank();
    }

    function test_StrictModeBlocksInstantRedeemAndWithdraw() public {
        _seedUsdr(alice, 10_000e6);
        vm.prank(alice);
        susdr.deposit(1_000e18, alice);

        vm.prank(gov);
        susdr.setStrictMode(true);

        vm.startPrank(alice);
        vm.expectRevert(Errors.CooldownNotStarted.selector);
        susdr.withdraw(100e18, alice, alice);
        vm.expectRevert(Errors.CooldownNotStarted.selector);
        susdr.redeem(100e18, alice, alice);
        vm.stopPrank();
    }

    // ---- Linear yield vesting ---------------------------------------------

    function test_TotalAssetsExcludesUnvestedYield() public {
        _seedUsdr(alice, 100_000e6); // 99_950e18 USDR
        vm.prank(alice);
        susdr.deposit(50_000e18, alice);

        // Mint yield to distributor and simulate a dropYield.
        uint256 yield = 500e18;
        _seedUsdr(bob, 10_000e6); // just to get some USDR to send in
        vm.prank(bob);
        usdr.transfer(address(distributor), yield);

        // We can't call dropYield directly (onlyDistributor). Instead prank as distributor.
        vm.prank(address(distributor));
        usdr.approve(address(susdr), yield);

        vm.prank(address(distributor));
        susdr.dropYield(yield);

        // Immediately after drop: unvested == yield, totalAssets ~ 50_000e18 principal.
        assertApproxEqAbs(susdr.totalAssets(), 50_000e18, 1, "principal only at t=0");

        // Halfway through vesting → about half the yield is unlocked.
        vm.warp(block.timestamp + VESTING / 2);
        assertApproxEqAbs(susdr.totalAssets(), 50_000e18 + yield / 2, 1e15, "half-vested");

        // After full vesting → all yield unlocked.
        vm.warp(block.timestamp + VESTING);
        assertApproxEqAbs(susdr.totalAssets(), 50_000e18 + yield, 1, "fully vested");
    }

    function test_DoubleDropExtendsVest() public {
        _seedUsdr(alice, 100_000e6);
        vm.prank(alice);
        susdr.deposit(50_000e18, alice);

        _seedUsdr(bob, 100_000e6);
        // First drop.
        vm.prank(bob);
        usdr.transfer(address(distributor), 200e18);
        vm.startPrank(address(distributor));
        usdr.approve(address(susdr), 200e18);
        susdr.dropYield(200e18);
        vm.stopPrank();

        vm.warp(block.timestamp + VESTING / 2);
        // Second drop overlaps.
        vm.prank(bob);
        usdr.transfer(address(distributor), 200e18);
        vm.startPrank(address(distributor));
        usdr.approve(address(susdr), 200e18);
        susdr.dropYield(200e18);
        vm.stopPrank();

        vm.warp(block.timestamp + VESTING + 1);
        // Everything is unlocked eventually.
        assertApproxEqAbs(susdr.totalAssets(), 50_000e18 + 400e18, 1e15, "both drops vested");
    }

    // ---- Admin -------------------------------------------------------------

    function test_SetCooldownPeriodMax() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        susdr.setCooldownPeriod(31 days);
    }

    function test_SetVestingPeriodMax() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        susdr.setVestingPeriod(61 days);
    }
}
