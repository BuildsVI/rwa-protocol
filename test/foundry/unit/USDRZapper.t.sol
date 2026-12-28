// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}          from "../TestBase.sol";
import {USDRZapper}        from "../../../src/periphery/USDRZapper.sol";
import {MockERC20}         from "../../mocks/MockERC20.sol";
import {MockWETH9}         from "../../mocks/MockWETH9.sol";
import {Errors}            from "../../../src/lib/Errors.sol";
import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice USDRZapper: pass-through, swap+mint, wrap into sUSDR, path config,
///                     slippage, and the native-ETH entry and exit.
///
///         The ETH paths are the ones that matter on Robinhood Chain, where
///         almost nobody holds USDG, so they run against a real WETH9 mock.
contract USDRZapperTest is TestBase {
    USDRZapper internal zapper;
    MockERC20  internal usdc;
    MockERC20  internal usdt;
    MockWETH9  internal weth;

    function setUp() public override {
        super.setUp();
        // Deploy alt-input mocks.
        usdc = new MockERC20("USD Coin", "USDC", 6);
        usdt = new MockERC20("Tether", "USDT", 6);
        weth = new MockWETH9();

        zapper = new USDRZapper(
            address(usdg),
            address(usdr),
            address(susdr),
            address(weth),
            address(router),
            gov
        );

        // Whitelist zapper for USDR primary mint.
        vm.prank(gov);
        usdr.setWhitelist(address(zapper), true);

        // Router rates: USDC->USDG, USDT->USDG at 1:1 (6-dec both).
        router.setRate(address(usdc), address(usdg), 1, 1);
        router.setRate(address(usdt), address(usdg), 1, 1);
        router.setRate(address(weth), address(usdg), 3_000e6, 1e18); // 1 WETH = 3000 USDG

        // Fund router with USDG for payout.
        usdg.mint(address(router), 10_000_000e6);

        // Governor configures paths.
        vm.startPrank(gov);
        zapper.setPath(address(usdc), _hopPath(address(usdc), 500, address(usdg)));
        zapper.setPath(address(usdt), _hopPath(address(usdt), 500, address(usdg)));
        zapper.setPath(address(weth), _hopPath(address(weth), 500, address(usdg)));
        vm.stopPrank();
    }

    function _hopPath(address a, uint24 fee, address b) internal pure returns (bytes memory) {
        // 20 bytes A | 3 bytes fee | 20 bytes B = 43 bytes.
        return abi.encodePacked(a, fee, b);
    }

    // ---- USDG pass-through ------------------------------------------------

    function test_ZapUsdgPassThrough() public {
        usdg.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdg.approve(address(zapper), 1_000e6);
        (uint256 usdrOut, uint256 sharesOut) = zapper.zapIn(address(usdg), 1_000e6, 1_000e6, 0, false);
        vm.stopPrank();
        assertEq(sharesOut, 0);
        assertGt(usdrOut, 0);
        assertEq(usdr.balanceOf(alice), usdrOut);
    }

    function test_ZapUsdgToSusdrWraps() public {
        usdg.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdg.approve(address(zapper), 1_000e6);
        (uint256 usdrOut, uint256 sharesOut) = zapper.zapIn(address(usdg), 1_000e6, 1_000e6, 0, true);
        vm.stopPrank();
        assertGt(sharesOut, 0, "shares minted");
        assertEq(susdr.balanceOf(alice), sharesOut);
        assertEq(usdr.balanceOf(alice), 0, "USDR was wrapped");
        assertEq(usdrOut, usdrOut);
    }

    // ---- USDC / USDT swap-then-mint ---------------------------------------

    function test_ZapUsdcSwapsThenMints() public {
        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(zapper), 1_000e6);
        (uint256 usdrOut, ) = zapper.zapIn(address(usdc), 1_000e6, 1_000e6, 0, false);
        vm.stopPrank();
        assertGt(usdrOut, 0);
        assertEq(usdr.balanceOf(alice), usdrOut);
    }

    function test_ZapUsdcSlippageEnforced() public {
        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(zapper), 1_000e6);
        vm.expectRevert(); // MockSwapRouter slippage OR Errors.SlippageExceeded
        zapper.zapIn(address(usdc), 1_000e6, 100_000e6, 0, false);
        vm.stopPrank();
    }

    function test_UnregisteredTokenReverts() public {
        MockERC20 randomTok = new MockERC20("Random", "RND", 18);
        randomTok.mint(alice, 1e18);
        vm.startPrank(alice);
        randomTok.approve(address(zapper), 1e18);
        vm.expectRevert(); // VenueDisabled
        zapper.zapIn(address(randomTok), 1e18, 0, 0, false);
        vm.stopPrank();
    }

    function test_ZapZeroAmountReverts() public {
        vm.expectRevert(Errors.ZeroAmount.selector);
        zapper.zapIn(address(usdg), 0, 0, 0, false);
    }

    function test_UsdgPassThroughSlippageEnforced() public {
        usdg.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdg.approve(address(zapper), 1_000e6);
        vm.expectRevert(); // SlippageExceeded on pass-through leg
        zapper.zapIn(address(usdg), 1_000e6, 100_000e6, 0, false);
        vm.stopPrank();
    }

    // ---- Governance --------------------------------------------------------

    function test_SetPathGovernorOnly() public {
        // OpenZeppelin Ownable2Step reverts with OwnableUnauthorizedAccount(caller).
        vm.expectRevert();
        zapper.setPath(address(usdc), _hopPath(address(usdc), 500, address(usdg)));
    }

    function test_SetPathForUsdgReverts() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        zapper.setPath(address(usdg), _hopPath(address(usdg), 500, address(usdg)));
    }

    function test_SetPathZeroAddress() public {
        vm.prank(gov);
        vm.expectRevert(Errors.ZeroAddress.selector);
        zapper.setPath(address(0), bytes(""));
    }

    function test_SweepReturnsResidual() public {
        usdc.mint(address(zapper), 42e6);
        vm.prank(gov);
        zapper.sweep(address(usdc), gov);
        assertEq(usdc.balanceOf(gov), 42e6);
    }

    function test_SweepZeroReceiver() public {
        vm.prank(gov);
        vm.expectRevert(Errors.ZeroAddress.selector);
        zapper.sweep(address(usdc), address(0));
    }

    // ---- Native ETH in and out ---------------------------------------------

    /// @notice A user holding only ETH can enter the senior tranche in one tx.
    function test_ZapInETHMintsUsdr() public {
        address eve = makeAddr("eve");
        vm.deal(eve, 10 ether);

        vm.prank(eve);
        (uint256 usdrOut, uint256 shares) = zapper.zapInETH{value: 1 ether}(0, 0, false);

        assertGt(usdrOut, 0, "ETH deposit minted USDR");
        assertEq(shares, 0, "not wrapped");
        assertEq(usdr.balanceOf(eve), usdrOut, "USDR delivered to the depositor");
        assertEq(address(zapper).balance, 0, "zapper keeps no ETH");
    }

    /// @notice And straight into the vault, still in one tx.
    function test_ZapInETHWrapsIntoSUsdr() public {
        address eve = makeAddr("eve");
        vm.deal(eve, 10 ether);

        vm.prank(eve);
        (, uint256 shares) = zapper.zapInETH{value: 1 ether}(0, 0, true);

        assertGt(shares, 0, "sUSDR shares minted");
        assertEq(susdr.balanceOf(eve), shares, "shares delivered to the depositor");
    }

    /// @notice The exit that mirrors it: USDR back out to native ETH.
    function test_ZapOutToETHReturnsNativeEth() public {
        address eve = makeAddr("eve");
        vm.deal(eve, 10 ether);

        vm.prank(gov);
        zapper.setUsdgToWethPath(abi.encodePacked(address(usdg), uint24(100), address(weth)));
        router.setRate(address(usdg), address(weth), 1e18, 3_000e6); // inverse of the in-rate

        // Back the router and the WETH mock so the unwrap can actually pay out.
        vm.deal(address(weth), 100 ether);
        deal(address(weth), address(router), 100 ether);

        vm.prank(eve);
        (uint256 usdrOut, ) = zapper.zapInETH{value: 1 ether}(0, 0, false);

        uint256 before = eve.balance;
        vm.startPrank(eve);
        usdr.approve(address(zapper), usdrOut);
        uint256 ethOut = zapper.zapOutToETH(usdrOut, 0, 0, payable(eve));
        vm.stopPrank();

        assertGt(ethOut, 0, "exit returned ETH");
        assertEq(eve.balance, before + ethOut, "paid in NATIVE eth");
        assertEq(address(zapper).balance, 0, "zapper keeps no ETH");
    }

    /// @notice Without a configured route the exit fails loudly, not silently.
    function test_ZapOutToETHRevertsWithoutRoute() public {
        address eve = makeAddr("eve");
        vm.deal(eve, 10 ether);

        vm.prank(eve);
        (uint256 usdrOut, ) = zapper.zapInETH{value: 1 ether}(0, 0, false);

        vm.startPrank(eve);
        usdr.approve(address(zapper), usdrOut);
        vm.expectRevert(abi.encodeWithSelector(Errors.VenueDisabled.selector, address(usdg)));
        zapper.zapOutToETH(usdrOut, 0, 0, payable(eve));
        vm.stopPrank();
    }

    function test_ZapInETHRejectsZeroValue() public {
        vm.expectRevert(Errors.ZeroAmount.selector);
        zapper.zapInETH{value: 0}(0, 0, false);
    }
}
