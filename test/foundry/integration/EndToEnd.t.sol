// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}          from "../TestBase.sol";
import {MockPriceProvider} from "../../mocks/MockPriceProvider.sol";

/// @notice End-to-end flow: mint → wrap → yield harvest → cooldown → claim.
///         Verifies the modules cooperate as expected.
contract EndToEndTest is TestBase {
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

    function test_FullSeniorLifecycle() public {
        // 1. Alice mints USDR via minter proxy.
        uint256 aliceUsdgIn = 100_000e6;
        uint256 aliceUsdr   = primaryMint(alice, aliceUsdgIn);
        assertEq(usdr.balanceOf(alice), aliceUsdr);

        // 2. Alice wraps USDR into sUSDR.
        vm.startPrank(alice);
        usdr.approve(address(susdr), type(uint256).max);
        uint256 shares = susdr.deposit(aliceUsdr, alice);
        vm.stopPrank();
        assertEq(susdr.balanceOf(alice), shares);

        // 3. Simulate treasury yield: donate 500 USDG to treasury (Morpho gain).
        usdg.mint(address(treasury), 500e6);

        // 4. Harvest routes yield through distributor → sUSDR.dropYield.
        treasury.harvest();

        // 5. Warp full vesting period → all yield unlocked to sUSDR.
        vm.warp(block.timestamp + VESTING + 1);
        uint256 assetsAfter = susdr.totalAssets();
        assertGt(assetsAfter, aliceUsdr, "assets grew from yield drop");

        // 6. Alice starts cooldown on all her shares.
        uint256 aliceShares = susdr.balanceOf(alice);
        vm.prank(alice);
        uint256 ticketId = susdr.cooldown(aliceShares);

        // 7. Warp past cooldown → claim.
        vm.warp(block.timestamp + COOLDOWN + 1);
        vm.prank(alice);
        uint256 claimed = susdr.claim(ticketId, alice);
        assertGt(claimed, aliceUsdr, "claimed more than deposited due to yield");
    }

    function test_JuniorAtmSubsidisesSeniorDividend() public {
        // Setup: give treasury some NAV, arm 10% premium on RWAX.
        primaryMint(alice, 100_000e6);
        uint256 nav = oracle.rwaxNAV();
        rwaxPx.set(address(rwax), nav + (nav * 1_000) / 10_000); // +10%
        // Fund router.
        usdg.mint(address(router), 10_000_000e6);

        uint256 sUsdrAssetsBefore = usdr.balanceOf(address(susdr));
        atm.execute(500e18, 0);
        // After ATM: some USDG was pushed into distributor → USDR minted → dropYield.
        // sUSDR received fresh USDR balance.
        uint256 sUsdrAssetsAfter = usdr.balanceOf(address(susdr));
        assertGt(sUsdrAssetsAfter, sUsdrAssetsBefore, "ATM subsidised sUSDR");
    }
}
