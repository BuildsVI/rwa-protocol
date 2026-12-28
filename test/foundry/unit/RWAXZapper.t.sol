// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase}    from "../TestBase.sol";
import {RWAXZapper, IRWAXStakingMin} from "../../../src/periphery/RWAXZapper.sol";
import {RWAXStaking} from "../../../src/periphery/RWAXStaking.sol";
import {MockWETH9}   from "../../mocks/MockWETH9.sol";
import {IWETH9}      from "../../../src/interfaces/external/IWETH9.sol";
import {IUniswapV3Router} from "../../../src/interfaces/external/IUniswapV3Router.sol";
import {Errors}      from "../../../src/lib/Errors.sol";
import {IERC20}      from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice RWAXZapper: the junior tranche's native-ETH door.
///
///         Users on Robinhood Chain hold ETH, not USDG, so `buyWithETH` and
///         `sellForETH` are the paths that actually matter. Both are exercised
///         here against a real WETH9 mock rather than an ERC-20 stand-in.
contract RWAXZapperTest is TestBase {
    RWAXZapper   internal zapper;
    RWAXStaking  internal staking;
    MockWETH9    internal weth;

    uint24  internal constant FEE = 3000;

    function setUp() public override {
        super.setUp();

        weth    = new MockWETH9();
        staking = new RWAXStaking(IERC20(address(rwax)), IERC20(address(usdg)), gov, gov, 7 days);

        zapper = new RWAXZapper(
            IERC20(address(usdg)),
            IERC20(address(rwax)),
            IWETH9(address(weth)),
            IUniswapV3Router(address(router)),
            IRWAXStakingMin(address(staking)),
            FEE,
            gov
        );

        // 1 WETH = 1,000 RWAX, and back. (Fixture supply is 1M RWAX.)
        router.setRate(address(weth), address(rwax), 1_000e18, 1e18);
        router.setRate(address(rwax), address(weth), 1e18, 1_000e18);

        // Fund the router so it can pay out either leg.
        vm.prank(treasurySeed);
        rwax.transfer(address(router), 500_000e18);
        vm.deal(address(weth), 1_000 ether); // backing for withdraw()
        deal(address(weth), address(router), 1_000 ether);

        vm.deal(alice, 100 ether);
    }

    // ---- Buy with native ETH ----------------------------------------------

    function test_BuyWithETHDeliversRwax() public {
        vm.prank(alice);
        uint256 out = zapper.buyWithETH{value: 1 ether}(0, false, alice);

        assertEq(out, 1_000e18, "1 ETH -> 1,000 RWAX at the mock rate");
        assertEq(rwax.balanceOf(alice), 1_000e18, "RWAX delivered to the buyer");
        assertEq(address(zapper).balance, 0, "zapper holds no ETH between txs");
        assertEq(rwax.balanceOf(address(zapper)), 0, "zapper holds no RWAX between txs");
    }

    function test_BuyWithETHAndStakeInOneTx() public {
        vm.prank(alice);
        uint256 out = zapper.buyWithETH{value: 1 ether}(0, true, alice);

        assertEq(rwax.balanceOf(alice), 0, "staked, not transferred");
        assertEq(staking.balanceOf(alice), out, "stake credited to the buyer");
    }

    function test_BuyWithETHRespectsSlippage() public {
        vm.prank(alice);
        vm.expectRevert();
        zapper.buyWithETH{value: 1 ether}(2_000e18, false, alice); // asks for 2x the rate
    }

    function test_BuyWithZeroETHReverts() public {
        vm.prank(alice);
        vm.expectRevert(RWAXZapper.ZeroAmount.selector);
        zapper.buyWithETH{value: 0}(0, false, alice);
    }

    function test_BuyToZeroReceiverReverts() public {
        vm.prank(alice);
        vm.expectRevert(Errors.ZeroAddress.selector);
        zapper.buyWithETH{value: 1 ether}(0, false, address(0));
    }

    // ---- Sell back to native ETH -------------------------------------------

    function test_SellForETHReturnsNativeEth() public {
        vm.prank(alice);
        zapper.buyWithETH{value: 1 ether}(0, false, alice);

        uint256 before = alice.balance;
        vm.startPrank(alice);
        rwax.approve(address(zapper), 1_000e18);
        uint256 ethOut = zapper.sellForETH(1_000e18, 0, payable(alice));
        vm.stopPrank();

        assertEq(ethOut, 1 ether, "round trip returns the ETH at the mock rate");
        assertEq(alice.balance, before + 1 ether, "paid in NATIVE eth, not WETH");
        assertEq(IERC20(address(weth)).balanceOf(address(zapper)), 0, "no WETH left behind");
    }

    function test_SellForETHRespectsSlippage() public {
        vm.prank(alice);
        zapper.buyWithETH{value: 1 ether}(0, false, alice);

        vm.startPrank(alice);
        rwax.approve(address(zapper), 1_000e18);
        vm.expectRevert();
        zapper.sellForETH(1_000e18, 2 ether, payable(alice));
        vm.stopPrank();
    }

    // ---- ERC-20 route ------------------------------------------------------

    function test_BuyWithTokenRequiresConfiguredRoute() public {
        usdg.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdg.approve(address(zapper), 1_000e6);
        vm.expectRevert(abi.encodeWithSelector(Errors.VenueDisabled.selector, address(usdg)));
        zapper.buyWithToken(address(usdg), 1_000e6, 0, false, alice);
        vm.stopPrank();
    }

    function test_BuyWithTokenWorksOnceRouted() public {
        // Single-hop USDG -> RWAX, which is all the mock router decodes.
        vm.prank(gov);
        zapper.setPathToRwax(address(usdg), abi.encodePacked(address(usdg), FEE, address(rwax)));
        router.setRate(address(usdg), address(rwax), 1e18, 1e6); // 1 USDG = 1 RWAX

        usdg.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdg.approve(address(zapper), 1_000e6);
        uint256 out = zapper.buyWithToken(address(usdg), 1_000e6, 0, false, alice);
        vm.stopPrank();

        assertEq(out, 1_000e18, "USDG route delivers RWAX");
        assertEq(rwax.balanceOf(alice), 1_000e18);
    }

    // ---- Admin -------------------------------------------------------------

    function test_OnlyOwnerCanSetRoutes() public {
        vm.prank(alice);
        vm.expectRevert();
        zapper.setPathToRwax(address(usdg), hex"00");
    }

    function test_PoolFeeMustBeAValidTier() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        zapper.setPoolFee(1234);

        vm.prank(gov);
        zapper.setPoolFee(500);
        assertEq(zapper.poolFee(), 500);
    }

    function test_PauseStopsBuying() public {
        vm.prank(gov);
        zapper.pause();

        vm.prank(alice);
        vm.expectRevert();
        zapper.buyWithETH{value: 1 ether}(0, false, alice);
    }
}
