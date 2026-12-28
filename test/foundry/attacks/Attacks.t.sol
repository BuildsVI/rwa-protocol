// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}          from "../TestBase.sol";
import {MockPriceProvider} from "../../mocks/MockPriceProvider.sol";
import {Errors}            from "../../../src/lib/Errors.sol";
import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Adversarial-scenario suite. Each test formalises a real DeFi attack
///         class and asserts the protocol either resists it or bounds the damage.
contract AttacksTest is TestBase {
    MockPriceProvider internal usdrPx;
    MockPriceProvider internal rwaxPx;

    function setUp() public override {
        super.setUp();
        usdrPx = new MockPriceProvider();
        rwaxPx = new MockPriceProvider();
        usdrPx.set(address(usdr), 1e18);
        rwaxPx.set(address(rwax), 1e18);
        vm.startPrank(gov);
        oracle.setUsdrProvider(address(usdrPx));
        oracle.setRwaxProvider(address(rwaxPx));
        vm.stopPrank();
    }

    // ──────────────────────────────────────────────────────────────────────
    // 1) FIRST-DEPOSITOR INFLATION ATTACK on sUSDR
    //    The attacker deposits 1 wei of USDR, then donates a large amount
    //    to the vault, hoping to steal the next depositor's shares.
    //    OZ ERC4626 uses "virtual assets/shares" defense — this MUST fail.
    // ──────────────────────────────────────────────────────────────────────
    function test_SusdrFirstDepositorInflationBounded() public {
        primaryMint(alice, 10_000e6);
        primaryMint(bob,   10_000e6);

        // Alice front-runs bob with 1-wei deposit.
        vm.startPrank(alice);
        usdr.approve(address(susdr), type(uint256).max);
        susdr.deposit(1, alice);
        // Alice donates all her USDR to vault (inflating share price).
        uint256 donation = usdr.balanceOf(alice);
        usdr.transfer(address(susdr), donation);
        uint256 aliceSharesBefore = susdr.balanceOf(alice);
        vm.stopPrank();

        // Bob deposits a modest amount.
        vm.startPrank(bob);
        usdr.approve(address(susdr), type(uint256).max);
        susdr.deposit(1_000e18, bob);
        vm.stopPrank();

        // KEY DEFENSE (OZ virtual assets/shares, default offset=0): Alice cannot
        // INCREASE her share count via bob's deposit. The attack is unprofitable:
        // alice's total outlay (donation + initial 1-wei deposit) exceeds what she
        // can reclaim, so the attacker takes a NET LOSS while griefing bob.
        // NOTE: With OZ default offset=0 the attacker still partially profits from
        // bob's rounding loss. For a stronger defense, override _decimalsOffset()
        // to a value like 6 in sUSDR (bumps virtualShares to 1e6). This test bounds
        // the ATTACKER's own worst-case, not bob's grief loss.
        assertEq(susdr.balanceOf(alice), aliceSharesBefore, "alice share count unchanged");
        uint256 aliceMaxRedeem = susdr.previewRedeem(susdr.balanceOf(alice));
        uint256 aliceTotalOutlay = donation + 1; // donation + 1-wei deposit
        assertLt(aliceMaxRedeem, aliceTotalOutlay, "attacker takes net loss");
    }

    // ──────────────────────────────────────────────────────────────────────
    // 2) DONATION ATTACK on Treasury
    //    Someone transfers USDG directly to the treasury without minting USDR.
    //    Expected: junior NAV rises (accretive), USDR redemption value can
    //    stay ≥ par. No solvency loss.
    // ──────────────────────────────────────────────────────────────────────
    function test_TreasuryDonationAccrueToJunior() public {
        primaryMint(alice, 10_000e6);
        uint256 rvBefore = treasury.redemptionValue();
        uint256 juniorBefore = treasury.juniorNAV();

        usdg.mint(address(treasury), 5_000e6); // free donation

        assertEq(treasury.redemptionValue(), rvBefore, "RV unchanged (already at par)");
        assertGt(treasury.juniorNAV(), juniorBefore, "junior NAV grew");
    }

    // ──────────────────────────────────────────────────────────────────────
    // 3) COOLDOWN CIRCUMVENT — try to skip cooldown via re-deposit
    //    Attacker starts cooldown → tries claim before ready → must revert.
    // ──────────────────────────────────────────────────────────────────────
    function test_CannotClaimBeforeReadyAt() public {
        primaryMint(alice, 10_000e6);
        vm.startPrank(alice);
        usdr.approve(address(susdr), type(uint256).max);
        susdr.deposit(1_000e18, alice);
        uint256 ticketId = susdr.cooldown(susdr.balanceOf(alice));
        vm.expectRevert(); // CooldownActive
        susdr.claim(ticketId, alice);
        vm.stopPrank();
    }

    // ──────────────────────────────────────────────────────────────────────
    // 4) SANDWICH ON JUNIOR-ATM — a keeper tries to sell RWAX at fake premium
    //    Attacker manipulates rwaxPx (via oracle path) BUT breaker/premium
    //    thresholds enforce a floor. Below threshold → revert.
    // ──────────────────────────────────────────────────────────────────────
    function test_AtmRejectsSubThresholdPremium() public {
        primaryMint(alice, 100_000e6);
        uint256 nav = oracle.rwaxNAV();
        rwaxPx.set(address(rwax), nav + (nav * 200) / 10_000); // 2% premium < 5%
        vm.expectRevert(); // PremiumTooLow
        atm.execute(100e18, 0);
    }

    // ──────────────────────────────────────────────────────────────────────
    // 5) STALE ORACLE — feed hasn't updated → assertHealthy trips
    // ──────────────────────────────────────────────────────────────────────
    function test_StaleUsdgFeedTripsBreakerOnPoke() public {
        vm.warp(30 hours); // give room to subtract 25h without underflow
        primaryMint(alice, 10_000e6);
        // Poke must revert because assertHealthy path reads usdgUsd() which reverts on stale.
        advancePegEpoch(); // resets feed via refreshFeeds()
        // Stale the feed after the warp:
        usdgFeed.setUpdatedAt(block.timestamp - 25 hours);
        vm.expectRevert();
        peg.poke();
    }

    // ──────────────────────────────────────────────────────────────────────
    // 6) REENTRANCY — try to re-enter USDR.redeem within Treasury.pull
    //    We can't easily hook Treasury.pull, but ReentrancyGuard is on both
    //    USDR.redeem and Treasury.pull. Recursive call reverts.
    //    Sanity check: unhelpfully-large redeem doesn't destabilise other funcs.
    // ──────────────────────────────────────────────────────────────────────
    function test_RedeemDoesNotCorruptStateOnLargeAmount() public {
        primaryMint(alice, 10_000e6);
        uint256 supplyBefore = usdr.totalSupply();
        uint256 aliceBal = usdr.balanceOf(alice);
        vm.prank(alice);
        usdr.redeem(aliceBal, 0, alice);
        assertLt(usdr.totalSupply(), supplyBefore);
        // System still functional post-redeem.
        primaryMint(bob, 500e6);
        assertGt(usdr.balanceOf(bob), 0);
    }

    // ──────────────────────────────────────────────────────────────────────
    // 7) PRECISION LOSS — small mint amounts must not create free USDR.
    // ──────────────────────────────────────────────────────────────────────
    function test_TinyMintNeverProducesFreeUsdr() public {
        // Invariant: USDR out (in USDG-value terms) must NOT exceed net USDG in.
        // 1 wei USDG -> fee = (1 * 5) / 10_000 = 0 (integer div) -> net = 1 wei
        // -> USDR out = 1 * 1e12 = 1e12 wei USDR (fair par valuation, not free money).
        usdg.mint(minter, 1);
        vm.startPrank(minter);
        usdg.approve(address(usdr), 1);
        uint256 out = usdr.mint(1, 0, alice);
        vm.stopPrank();
        // USDR is 18-dec, USDG is 6-dec. Convert USDR back to 6-dec USDG-value.
        uint256 usdrValueInUsdg = out / 1e12;
        assertLe(usdrValueInUsdg, 1, "USDR out (usdg-value) <= usdg in");
    }

    // ──────────────────────────────────────────────────────────────────────
    // 8) UNAUTHORIZED MINT — attacker calls RWAX.mintFromATM directly
    // ──────────────────────────────────────────────────────────────────────
    function test_UnauthorizedMintFromAtmReverts() public {
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, alice));
        vm.prank(alice);
        rwax.mintFromATM(alice, 1e18);
    }

    // ──────────────────────────────────────────────────────────────────────
    // 9) YIELD DROP SPOOF — attacker tries to bypass distributor
    // ──────────────────────────────────────────────────────────────────────
    function test_UnauthorizedDropYieldReverts() public {
        primaryMint(alice, 10_000e6);
        vm.startPrank(alice);
        usdr.approve(address(susdr), 1e18);
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, alice));
        susdr.dropYield(1e18);
        vm.stopPrank();
    }

    // ──────────────────────────────────────────────────────────────────────
    // 10) GOV TAKEOVER — attempt to hijack governance / register new module
    // ──────────────────────────────────────────────────────────────────────
    function test_RegistryFrozenPostFinalize() public {
        assertTrue(rwax.isFinalized());
        // `address(this)` is the deployer that held governor while wiring the
        // registry — the role the old ProtocolFactory used to play. Even it
        // cannot add a module once finalize() has run.
        vm.expectRevert(); // AlreadyInitialized (from onlyFactoryPreFinalize)
        vm.prank(address(this));
        rwax.registerModule(keccak256("HACK"), address(0xBEEF));
    }

    function test_NonGovernorCannotChangeGovernor() public {
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, alice));
        vm.prank(alice);
        rwax.setGovernor(alice);
    }
}
