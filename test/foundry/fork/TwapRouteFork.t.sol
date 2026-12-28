// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";

import {UniswapV3TwapProvider} from "../../../src/support/UniswapV3TwapProvider.sol";

/// @dev The provider only ever asks RWAX for `governor()`.
contract GovStub {
    address public governor;
    constructor(address g) { governor = g; }
}

interface IAggV3 {
    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80);
}

/// @title  TwapRouteFork
/// @notice Validates two-hop TWAP pricing against the live chain.
///
///         RWAX will trade against WETH, not USDG, so its USD price is composed
///         from two pools. There is no RWAX pool yet to test that on — but the
///         tokenized equities have BOTH a `/USDG` and a `/WETH` pool, which
///         makes them a perfect proxy: price NVDA through the two-hop WETH route
///         and check it against (a) the single-hop USDG route and (b) the
///         independent Chainlink NVDA/USD feed. If the composition were wrong —
///         inverted tick, wrong decimals, wrong leg — those would not agree.
contract TwapRouteForkTest is Test {
    address constant USDG      = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address constant WETH      = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    address constant USDG_FEED = 0x61B7e5650328764B076A108EFF5fa7282a1B9aD2;

    address constant NVDA      = 0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC;
    address constant NVDA_FEED = 0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15;

    // Deepest live pools, measured on chain.
    address constant POOL_NVDA_USDG = 0xd4EB21209C4D6093f80B5b84f5C45cc093EA14a3; // 0.05%
    address constant POOL_NVDA_WETH = 0xC0Be1cb0f674D9737C72B2A63fC542361185b807; // 0.30%, ~44 WETH
    address constant POOL_WETH_USDG = 0x52e65B17fB6E5BA00Ed806f37Afcd2DaA50271Ca; // 0.01%, ~1224 WETH

    address internal governor = makeAddr("governor");
    UniswapV3TwapProvider internal twap;

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);

        GovStub rwax = new GovStub(governor);
        twap = new UniswapV3TwapProvider(address(rwax), USDG, USDG_FEED);
    }

    modifier onlyFork() {
        if (address(twap) == address(0)) {
            console2.log("ROBINHOOD_RPC_URL unset - skipping fork test");
            return;
        }
        _;
    }

    /// @notice The bridge pool can actually serve a 30-minute window.
    function test_BridgePoolHasEnoughObservations() public onlyFork {
        vm.prank(governor);
        twap.setRouteVia(NVDA, POOL_NVDA_WETH, POOL_WETH_USDG);
        // Would have reverted with InsufficientObservations if cardinality < 2.
        assertGt(twap.priceInUsdg(NVDA), 0);
    }

    /// @notice Two-hop through WETH agrees with the direct USDG pool.
    function test_TwoHopMatchesSingleHop() public onlyFork {
        vm.startPrank(governor);
        twap.setRoute(NVDA, POOL_NVDA_USDG);
        uint256 direct = twap.priceInUsdg(NVDA);

        twap.setRouteVia(NVDA, POOL_NVDA_WETH, POOL_WETH_USDG);
        uint256 composed = twap.priceInUsdg(NVDA);
        vm.stopPrank();

        console2.log("NVDA via USDG      (1e18):", direct);
        console2.log("NVDA via WETH/USDG (1e18):", composed);

        assertGt(direct, 0, "direct route priced");
        assertGt(composed, 0, "composed route priced");

        // Two independent venues with different fee tiers; they will not be
        // identical, but a correct composition lands well inside 10%.
        uint256 diff = direct > composed ? direct - composed : composed - direct;
        assertLt((diff * 100) / direct, 10, "two-hop deviates >10% from direct");
    }

    /// @notice The composed price agrees with Chainlink, which shares no code path.
    function test_TwoHopMatchesChainlink() public onlyFork {
        vm.prank(governor);
        twap.setRouteVia(NVDA, POOL_NVDA_WETH, POOL_WETH_USDG);

        uint256 composed = twap.priceUsd(NVDA); // 1e18 USD

        (, int256 ans,,,) = IAggV3(NVDA_FEED).latestRoundData();
        uint256 chainlink = uint256(ans) * 1e10; // 8dp -> 18dp

        console2.log("NVDA composed USD:", composed);
        console2.log("NVDA chainlink USD:", chainlink);

        uint256 diff = composed > chainlink ? composed - chainlink : chainlink - composed;
        // The feed is hours stale outside market hours and the pool keeps
        // trading, so allow a wide band. This is a sanity check on magnitude and
        // orientation, not a precision assertion.
        assertLt((diff * 100) / chainlink, 25, "composed price is not in Chainlink's ballpark");
    }

    /// @notice A bridge that is not `mid/USDG` must be rejected outright.
    function test_RejectsBogusBridge() public onlyFork {
        vm.prank(governor);
        vm.expectRevert();
        twap.setRouteVia(NVDA, POOL_NVDA_WETH, POOL_NVDA_USDG); // not a WETH/USDG pool
    }

    /// @notice A "two-hop" whose first leg already ends in USDG is a config error.
    function test_RejectsUsdgAsIntermediate() public onlyFork {
        vm.prank(governor);
        vm.expectRevert();
        twap.setRouteVia(NVDA, POOL_NVDA_USDG, POOL_WETH_USDG);
    }

    /// @notice Only the governor may repoint where a price comes from.
    function test_OnlyGovernorCanSetRoutes() public onlyFork {
        vm.expectRevert();
        twap.setRouteVia(NVDA, POOL_NVDA_WETH, POOL_WETH_USDG);
    }
}
