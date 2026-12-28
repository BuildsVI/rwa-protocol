// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {TestBase}           from "../TestBase.sol";
import {IERC20}             from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Errors}             from "../../../src/lib/Errors.sol";
import {IUniswapV3Router}   from "../../../src/interfaces/external/IUniswapV3Router.sol";
import {StockBasketAdapter} from "../../../src/support/adapters/StockBasketAdapter.sol";
import {MockERC20}          from "../../mocks/MockERC20.sol";
import {MockAggregator}     from "../../mocks/MockAggregator.sol";

/// @title Regression tests for the pre-launch audit findings.
/// @notice One test per finding in docs/AUDIT-FINDINGS.md that is testable
///         without a live chain.
///
/// @dev    Most of these were checked by reverting the fix and confirming they
///         go red, so they are real guards rather than restatements of current
///         behaviour. Verified failing against the pre-fix code:
///
///           test_H1_CooldownDoesNotInflateSharePriceForOthers
///             → share price 1.0 → 2.0 the moment a cooldown is queued
///           test_H1_TicketAssetsSurviveOtherHoldersExiting
///             → claim() reverts ERC20InsufficientBalance
///
///         test_H1_ReservationIsReleasedOnClaim passes either way: it guards
///         the accounting of `reservedForTickets` itself, which was correct
///         before — the bug was that nothing consumed it. Keep it anyway, since
///         a future change that forgets to decrement on claim would silently
///         write the vault down over time.
contract AuditRegressionsTest is TestBase {
    // =====================================================================
    //  C-1 — the router interface must be the SwapRouter02 shape.
    // =====================================================================

    /// @notice The struct shape determines the function selector, and the
    ///         selector determines whether any swap in the protocol works on
    ///         mainnet at all. Robinhood Chain deploys SwapRouter02, whose
    ///         exactInput* structs have NO `deadline` field.
    ///
    ///         Encoding through the interface and checking the first four
    ///         bytes pins this down: re-adding `deadline` moves the selector to
    ///         0x414bf389 and fails here instead of on mainnet.
    function test_C1_RouterInterfaceIsSwapRouter02Shape() public pure {
        IUniswapV3Router.ExactInputSingleParams memory single =
            IUniswapV3Router.ExactInputSingleParams({
                tokenIn: address(1),
                tokenOut: address(2),
                fee: 3000,
                recipient: address(3),
                amountIn: 1,
                amountOutMinimum: 0,
                sqrtPriceLimitX96: 0
            });
        bytes memory cd = abi.encodeCall(IUniswapV3Router.exactInputSingle, (single));
        bytes4 sel;
        // solhint-disable-next-line no-inline-assembly
        assembly { sel := mload(add(cd, 32)) }

        assertEq(sel, bytes4(0x04e45aaf), "exactInputSingle must be the SwapRouter02 selector");
        assertTrue(sel != bytes4(0x414bf389), "must NOT be the SwapRouter v1 selector");

        IUniswapV3Router.ExactInputParams memory multi = IUniswapV3Router.ExactInputParams({
            path: hex"00",
            recipient: address(3),
            amountIn: 1,
            amountOutMinimum: 0
        });
        bytes memory cd2 = abi.encodeCall(IUniswapV3Router.exactInput, (multi));
        bytes4 sel2;
        // solhint-disable-next-line no-inline-assembly
        assembly { sel2 := mload(add(cd2, 32)) }

        assertEq(sel2, bytes4(0xb858183f), "exactInput must be the SwapRouter02 selector");
        assertTrue(sel2 != bytes4(0xc04b8d59), "must NOT be the SwapRouter v1 selector");
    }

    // =====================================================================
    //  H-1 — cooldown tickets must not inflate the share price.
    // =====================================================================

    /// @notice `cooldown()` burns shares. If the underlying assets stay inside
    ///         totalAssets(), the price per share jumps for everyone left in
    ///         the vault until the ticket is claimed, then drops back.
    function test_H1_CooldownDoesNotInflateSharePriceForOthers() public {
        _seedVault(alice, 1_000e18);
        _seedVault(bob, 1_000e18);

        uint256 bobShares = susdr.balanceOf(bob);
        uint256 priceBefore = susdr.convertToAssets(1e18);

        // Read the balance BEFORE the prank: vm.prank applies to the next call
        // and a view read consumes it, which would run cooldown() as the test
        // contract instead of alice.
        uint256 aliceShares = susdr.balanceOf(alice);
        vm.prank(alice);
        susdr.cooldown(aliceShares);

        assertEq(
            susdr.convertToAssets(1e18),
            priceBefore,
            "queuing a cooldown must not move the share price for remaining holders"
        );
        assertEq(susdr.balanceOf(bob), bobShares, "bob's shares untouched");
    }

    /// @notice The assets backing an open ticket must be reserved, or a later
    ///         redeemer drains them and the queued user's claim reverts.
    function test_H1_TicketAssetsSurviveOtherHoldersExiting() public {
        _seedVault(alice, 1_000e18);
        _seedVault(bob, 1_000e18);

        uint256 aliceShares = susdr.balanceOf(alice);
        vm.prank(alice);
        uint256 ticketId = susdr.cooldown(aliceShares);

        // Bob exits completely through the instant path.
        uint256 bobShares = susdr.balanceOf(bob);
        vm.prank(bob);
        susdr.redeem(bobShares, bob, bob);

        vm.warp(block.timestamp + susdr.cooldownPeriod() + 1);
        vm.prank(alice);
        uint256 got = susdr.claim(ticketId, alice);

        assertGt(got, 0, "ticket must still pay out after other holders exit");
        assertGe(usdr.balanceOf(alice), got, "alice received the reserved assets");
    }

    /// @notice The reservation must be released on claim, or totalAssets()
    ///         under-reports forever and the vault writes itself down.
    function test_H1_ReservationIsReleasedOnClaim() public {
        _seedVault(alice, 1_000e18);
        _seedVault(bob, 1_000e18);

        // Bob's claim on the vault before alice does anything. Not 1_000e18:
        // the 5 bps USDR mint fee means he deposited 999.5.
        uint256 bobAssetsBefore = susdr.convertToAssets(susdr.balanceOf(bob));

        uint256 aliceShares = susdr.balanceOf(alice);
        vm.prank(alice);
        uint256 ticketId = susdr.cooldown(aliceShares);
        assertGt(susdr.reservedForTickets(), 0, "assets reserved while queued");

        vm.warp(block.timestamp + susdr.cooldownPeriod() + 1);
        vm.prank(alice);
        susdr.claim(ticketId, alice);

        assertEq(susdr.reservedForTickets(), 0, "reservation released on claim");
        assertApproxEqAbs(
            susdr.convertToAssets(susdr.balanceOf(bob)),
            bobAssetsBefore,
            2,
            "bob's claim on the vault is unchanged by alice's round trip"
        );
    }

    // =====================================================================
    //  H-2 — the Buffer must not be a one-way sink.
    // =====================================================================

    /// @notice Before the fix nothing anywhere called Buffer.drain(), so USDG
    ///         spilled into the Buffer could never be recovered by anyone,
    ///         including governance. The call below only compiles if the
    ///         withdrawal path exists.
    function test_H2_DrawFromBufferIsGovernorGated() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, alice));
        distributor.drawFromBuffer(1e6);
    }

    /// @notice And it must actually be reachable by the governor, rather than
    ///         existing but being gated on something unsatisfiable.
    function test_H2_GovernorReachesTheDrawPath() public {
        vm.prank(gov);
        // Zero amount is rejected before any authorization-independent work,
        // which proves the governor passed the access check.
        vm.expectRevert(Errors.ZeroAmount.selector);
        distributor.drawFromBuffer(0);
    }

    // =====================================================================
    //  M-3 — heartbeat ceiling must accommodate real Chainlink cadence.
    // =====================================================================

    /// @notice Robinhood Chain's equity feeds publish with an 86400s heartbeat.
    ///         The old 6h ceiling made it impossible to configure an asset that
    ///         should not freeze the protocol overnight.
    function test_M3_HeartbeatCeilingAllowsRealFeedCadence() public {
        (StockBasketAdapter basket, MockERC20 stock, MockAggregator feed) = _deployBasket();

        vm.prank(gov);
        basket.registerStock(
            address(stock),
            address(feed),
            24 hours, // reverted InvalidConfig before the fix
            1_000,
            abi.encodePacked(address(usdg), uint24(3000), address(stock)),
            abi.encodePacked(address(stock), uint24(3000), address(usdg))
        );

        assertEq(basket.stockCount(), 1, "stock registered");
    }

    /// @notice The ceiling still has to bound something, or the market-hours
    ///         freeze becomes unconfigurable in the other direction.
    function test_M3_HeartbeatCeilingStillBounded() public {
        (StockBasketAdapter basket, MockERC20 stock, MockAggregator feed) = _deployBasket();

        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        basket.registerStock(address(stock), address(feed), 49 hours, 1_000, "", "");
    }

    // =====================================================================
    //  helpers
    // =====================================================================

    function _seedVault(address who, uint256 usdrAmount) internal {
        // Mint USDR through the whitelisted primary path so supply and Treasury
        // collateral stay consistent, rather than conjuring balances with deal().
        uint256 usdgIn = (usdrAmount * 1e6) / 1e18;
        usdg.mint(minter, usdgIn);

        vm.startPrank(minter);
        usdg.approve(address(usdr), usdgIn);
        uint256 minted = usdr.mint(usdgIn, 0, who);
        vm.stopPrank();

        vm.startPrank(who);
        IERC20(address(usdr)).approve(address(susdr), minted);
        susdr.deposit(minted, who);
        vm.stopPrank();
    }

    function _deployBasket()
        internal
        returns (StockBasketAdapter basket, MockERC20 stock, MockAggregator feed)
    {
        basket = new StockBasketAdapter(
            address(rwax), address(usdg), address(router), "test-basket"
        );
        stock = new MockERC20("Apple", "AAPL", 18);
        feed = new MockAggregator(8, "AAPL / USD", 312_41000000);
    }
}
