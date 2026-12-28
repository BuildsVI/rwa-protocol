// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {IERC20}         from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IWETH9}           from "../../../src/interfaces/external/IWETH9.sol";
import {IUniswapV3Router} from "../../../src/interfaces/external/IUniswapV3Router.sol";

/// @title  EthZapFork
/// @notice Proves the ETH-first premise against the live chain.
///
///         The whole protocol was re-pointed at WETH on the strength of two
///         claims: that Robinhood Chain's gas token is ether and its WETH is a
///         real WETH9, and that the WETH<->USDG bridge is deep enough to route
///         every user through without meaningful cost. Neither is worth
///         assuming — a wrong answer to either makes every zap in the protocol
///         either revert or quietly rob the user.
contract EthZapForkTest is Test {
    address constant USDG   = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address constant WETH   = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    address constant ROUTER = 0xCaf681a66D020601342297493863E78C959E5cb2; // SwapRouter02
    uint24  constant BRIDGE_FEE = 100; // 0.01%

    bool internal onFork;

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        onFork = true;
    }

    modifier fork() {
        if (!onFork) { console2.log("ROBINHOOD_RPC_URL unset - skipping"); return; }
        _;
    }

    /// @notice The chain's native gas token is ether, and WETH round-trips it.
    function test_NativeGasTokenIsEtherAndWrapsCleanly() public fork {
        address u = makeAddr("wrapper");
        vm.deal(u, 5 ether);

        vm.startPrank(u);
        IWETH9(WETH).deposit{value: 3 ether}();
        assertEq(IERC20(WETH).balanceOf(u), 3 ether, "deposit() must wrap native ETH 1:1");
        assertEq(u.balance, 2 ether, "native balance debited");

        IWETH9(WETH).withdraw(3 ether);
        assertEq(IERC20(WETH).balanceOf(u), 0, "withdraw() burns WETH");
        assertEq(u.balance, 5 ether, "native ETH returned 1:1");
        vm.stopPrank();
    }

    /// @notice ETH -> USDG through the bridge, at a sane rate and low cost.
    ///         This is the hop every senior-tranche ETH deposit takes.
    function test_EthToUsdgBridgeIsCheapAndDeep() public fork {
        address u = makeAddr("depositor");
        vm.deal(u, 10 ether);

        vm.startPrank(u);
        IWETH9(WETH).deposit{value: 1 ether}();
        IERC20(WETH).approve(ROUTER, type(uint256).max);

        uint256 out1 = IUniswapV3Router(ROUTER).exactInput(IUniswapV3Router.ExactInputParams({
            path:             abi.encodePacked(WETH, BRIDGE_FEE, USDG),
            recipient:        u,
            amountIn:         1 ether,
            amountOutMinimum: 0
        }));
        vm.stopPrank();

        uint256 usdPerEth = out1 / 1e6;
        console2.log("1 ETH ->", out1, "USDG units; ~USD/ETH =", usdPerEth);

        // Orientation and magnitude: a wrong decimal or an inverted leg lands
        // orders of magnitude outside this.
        assertGt(usdPerEth, 500,   "1 ETH should fetch far more than 500 USDG");
        assertLt(usdPerEth, 20000, "1 ETH should fetch far less than 20000 USDG");
    }

    /// @notice Depth check: routing 5 ETH must not cost materially more per unit
    ///         than routing 0.1 ETH. If the bridge were thin, every ETH user
    ///         would silently eat the difference on the way in.
    function test_BridgeDepthHoldsForRealSizes() public fork {
        uint256 smallRate = _quoteEthToUsdg(0.1 ether) * 10;  // normalise to 1 ETH
        uint256 largeRate = _quoteEthToUsdg(5 ether) / 5;

        console2.log("per-ETH rate at 0.1 ETH:", smallRate);
        console2.log("per-ETH rate at 5   ETH:", largeRate);

        uint256 slipBps = ((smallRate - largeRate) * 10_000) / smallRate;
        console2.log("slippage over 5 ETH (bps):", slipBps);
        assertLt(slipBps, 100, "5 ETH through the bridge should cost well under 1%");
    }

    /// @notice The round trip ETH -> USDG -> ETH loses only fees, not a leg.
    function test_RoundTripEthUsdgEth() public fork {
        address u = makeAddr("roundtripper");
        vm.deal(u, 5 ether);

        vm.startPrank(u);
        IWETH9(WETH).deposit{value: 1 ether}();
        IERC20(WETH).approve(ROUTER, type(uint256).max);
        IERC20(USDG).approve(ROUTER, type(uint256).max);

        uint256 usdg = IUniswapV3Router(ROUTER).exactInput(IUniswapV3Router.ExactInputParams({
            path: abi.encodePacked(WETH, BRIDGE_FEE, USDG), recipient: u,
            amountIn: 1 ether, amountOutMinimum: 0
        }));
        uint256 back = IUniswapV3Router(ROUTER).exactInput(IUniswapV3Router.ExactInputParams({
            path: abi.encodePacked(USDG, BRIDGE_FEE, WETH), recipient: u,
            amountIn: usdg, amountOutMinimum: 0
        }));
        IWETH9(WETH).withdraw(back);
        vm.stopPrank();

        console2.log("1 ETH round-tripped back to (wei):", back);
        // Two 0.01% fees plus price impact. Anything worse than 1% means the
        // route is not viable as a user-facing path.
        assertGt(back, 0.99 ether, "round trip lost more than 1%");
        assertLt(back, 1 ether,    "round trip cannot be profitable");
    }

    function _quoteEthToUsdg(uint256 amountIn) internal returns (uint256 out) {
        address u = makeAddr(string(abi.encodePacked("q", amountIn)));
        vm.deal(u, amountIn + 1 ether);
        vm.startPrank(u);
        IWETH9(WETH).deposit{value: amountIn}();
        IERC20(WETH).approve(ROUTER, type(uint256).max);
        out = IUniswapV3Router(ROUTER).exactInput(IUniswapV3Router.ExactInputParams({
            path: abi.encodePacked(WETH, BRIDGE_FEE, USDG), recipient: u,
            amountIn: amountIn, amountOutMinimum: 0
        }));
        vm.stopPrank();
    }
}
