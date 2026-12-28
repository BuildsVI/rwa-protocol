// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20}           from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {StockBasketAdapter}    from "../src/support/adapters/StockBasketAdapter.sol";
import {UniswapV3TwapProvider} from "../src/support/UniswapV3TwapProvider.sol";
import {NAVOracle}             from "../src/support/NAVOracle.sol";
import {PegController}         from "../src/engine/PegController.sol";
import {JuniorATM}             from "../src/engine/JuniorATM.sol";
import {Buffer}                from "../src/support/Buffer.sol";
import {RWAXZapper}            from "../src/periphery/RWAXZapper.sol";
import {USDRZapper}            from "../src/periphery/USDRZapper.sol";
import {StrategicReserve}      from "../src/treasury/StrategicReserve.sol";

interface IUniswapV3FactoryMin {
    function getPool(address t0, address t1, uint24 fee) external view returns (address);
}

interface IUniswapV3PoolMin {
    function slot0() external view returns (
        uint160 sqrtPriceX96, int24 tick, uint16 observationIndex,
        uint16 observationCardinality, uint16 observationCardinalityNext,
        uint8 feeProtocol, bool unlocked
    );
    function increaseObservationCardinalityNext(uint16 observationCardinalityNext) external;
}

/// @title Configure
/// @notice Third-phase script. Runs AFTER Deploy.s.sol and BootstrapLP.s.sol.
///
///         Turns the deployed-but-idle protocol into a running one:
///
///           1. Grow the RWAX/WETH pool's oracle cardinality so a 30-minute
///              TWAP is actually observable. A fresh V3 pool ships with
///              cardinality 1 — `observe()` over any real window reverts until
///              this is done, which would make the TWAP provider (and with it
///              the ATM and peg engine) permanently unusable.
///           2. Point the TWAP provider at the pool and register it on the
///              NAVOracle, so rwaxUsd() stops collapsing to NAV and
///              rwaxPremiumBps() can be non-zero.
///           3. Register the nine basket equities on the StockBasketAdapter
///              with their real Chainlink feeds and single-hop Uniswap paths
///              built from the deepest live <STOCK>/USDG pools.
///           4. Seed the Buffer so `monthsOfCoverX100()` has a non-zero anchor.
///           5. Optionally enable PegController.poke().
///
/// @dev    Every step is individually skippable via env flags so this can be
///         re-run to fix a single item without redoing the rest.
contract Configure is Script {
    string  DEPLOYMENT_JSON;
    address UNISWAP_V3_FACTORY;
    address USDG;

    address RWAX;
    address NAV_ORACLE;
    address TWAP_PROVIDER;
    address STOCK_BASKET;
    address PEG_CONTROLLER;
    address JUNIOR_ATM;
    address BUFFER;
    address WETH;
    address RWAX_ZAPPER;
    address USDR_ZAPPER;
    address STRATEGIC_RESERVE;

    uint24  LAUNCH_FEE_TIER;
    uint24  BRIDGE_FEE_TIER;
    uint16  TWAP_CARDINALITY;
    uint32  STOCK_HEARTBEAT;
    uint256 BUFFER_SEED_USDG;
    uint256 RESERVE_RWAX_AMOUNT;
    bool    ENABLE_POKE;

    /// @dev Ticker-ordered arrays. Index i of each refers to the same asset.
    ///      Weights sum to 10_000. Fee tiers are the deepest live pool per
    ///      pair as measured on-chain; see script/addresses.js `pools`.
    struct Stock {
        address token;
        address feed;
        uint24  feeTier;    // tier of the pool this stock routes through
        uint16  weightBps;
        string  ticker;
        bool    viaWeth;    // route USDG <-> WETH <-> stock instead of direct
    }

    function run() external {
        _readEnv();
        _readDeployments();

        vm.startBroadcast();

        _configureTwap();
        _configureRoutes();
        _configureBasket();
        _seedBuffer();
        _seedReserve();
        _enablePoke();

        vm.stopBroadcast();

        console2.log("");
        console2.log("Configure complete.");
    }

    // =========================================================================

    function _configureTwap() internal {
        if (TWAP_PROVIDER == address(0) || NAV_ORACLE == address(0)) {
            console2.log("[twap] skipped (addresses missing)");
            return;
        }

        // RWAX trades against WETH, so its price in the protocol's accounting
        // unit is composed of two hops: RWAX/WETH, then the existing deep
        // WETH/USDG pool.
        address pool = IUniswapV3FactoryMin(UNISWAP_V3_FACTORY).getPool(RWAX, WETH, LAUNCH_FEE_TIER);
        require(pool != address(0), "RWAX/WETH pool does not exist - run BootstrapLP first");
        console2.log("[twap] RWAX/WETH pool:", pool);

        address bridge = IUniswapV3FactoryMin(UNISWAP_V3_FACTORY).getPool(WETH, USDG, BRIDGE_FEE_TIER);
        require(bridge != address(0), "WETH/USDG bridge pool not found");
        console2.log("[twap] WETH/USDG bridge:", bridge);

        // A fresh pool has cardinality 1. `observe()` over the TWAP window
        // reverts until there are enough slots AND enough elapsed time to
        // fill them. Requesting them now starts the clock. The bridge pool is
        // long-established and already carries thousands of slots.
        (, , , uint16 cardinality, uint16 cardinalityNext, , ) = IUniswapV3PoolMin(pool).slot0();
        console2.log("[twap] cardinality now:", cardinality);
        if (cardinalityNext < TWAP_CARDINALITY) {
            IUniswapV3PoolMin(pool).increaseObservationCardinalityNext(TWAP_CARDINALITY);
            console2.log("[twap] requested cardinalityNext:", TWAP_CARDINALITY);
        }

        // setRouteVia() requires cardinality >= 2 on BOTH pools, which the call
        // above only guarantees once a second observation has been written. If
        // we are still at 1, defer — the launch runner retries this step.
        (, , , cardinality, , , ) = IUniswapV3PoolMin(pool).slot0();
        if (cardinality < 2) {
            console2.log("[twap] cardinality still 1 - re-run this step after the first swap");
            return;
        }

        UniswapV3TwapProvider(TWAP_PROVIDER).setRouteVia(RWAX, pool, bridge);
        console2.log("[twap] two-hop route set for RWAX (RWAX/WETH -> WETH/USDG)");

        NAVOracle(NAV_ORACLE).setRwaxProvider(TWAP_PROVIDER);
        console2.log("[twap] NAVOracle.rwaxProvider set");
        console2.log("       (usdrProvider intentionally left unset until a USDR pool exists;");
        console2.log("        NAVOracle falls back to par, which is correct while none trades)");
    }

    /// @notice Wire every swap route that the RWAX/WETH topology implies.
    ///
    /// @dev    With RWAX paired against WETH rather than USDG, nothing that
    ///         moves between RWAX and the accounting unit is single-hop any
    ///         more. Each of these is a path a contract will take at runtime,
    ///         and each one is dead — reverting on first use — if unset:
    ///
    ///           JuniorATM   sells minted RWAX for USDG   RWAX -> WETH -> USDG
    ///           RWAXZapper  lets USDG holders buy RWAX   USDG -> WETH -> RWAX
    ///           USDRZapper  accepts WETH deposits        WETH -> USDG
    ///           USDRZapper  pays ETH exits               USDG -> WETH
    ///
    ///         The ETH legs themselves need no path: RWAXZapper swaps
    ///         WETH<->RWAX single-hop against the launch pool directly.
    function _configureRoutes() internal {
        if (JUNIOR_ATM != address(0)) {
            bytes memory atmPath = abi.encodePacked(RWAX, LAUNCH_FEE_TIER, WETH, BRIDGE_FEE_TIER, USDG);
            JuniorATM(JUNIOR_ATM).setSwapPath(atmPath);
            console2.log("[routes] JuniorATM path set: RWAX -> WETH -> USDG");
        } else {
            console2.log("[routes] JuniorATM missing - mNAV engine cannot sell, skipping");
        }

        if (RWAX_ZAPPER != address(0)) {
            bytes memory buyPath = abi.encodePacked(USDG, BRIDGE_FEE_TIER, WETH, LAUNCH_FEE_TIER, RWAX);
            RWAXZapper(payable(RWAX_ZAPPER)).setPathToRwax(USDG, buyPath);
            console2.log("[routes] RWAXZapper USDG route set: USDG -> WETH -> RWAX");
        } else {
            console2.log("[routes] RWAXZapper missing - skipping");
        }

        if (USDR_ZAPPER != address(0)) {
            USDRZapper z = USDRZapper(payable(USDR_ZAPPER));
            z.setPath(WETH, abi.encodePacked(WETH, BRIDGE_FEE_TIER, USDG));
            console2.log("[routes] USDRZapper WETH-in route set: WETH -> USDG");
            z.setUsdgToWethPath(abi.encodePacked(USDG, BRIDGE_FEE_TIER, WETH));
            console2.log("[routes] USDRZapper ETH-out route set: USDG -> WETH");
        } else {
            console2.log("[routes] USDRZapper missing - senior ETH entry is dead, skipping");
        }
    }

    function _configureBasket() internal {
        if (STOCK_BASKET == address(0)) {
            console2.log("[basket] skipped (no adapter)");
            return;
        }

        Stock[9] memory list = _basket();
        StockBasketAdapter adapter = StockBasketAdapter(STOCK_BASKET);

        for (uint256 i = 0; i < list.length; i++) {
            Stock memory s = list[i];
            if (s.token == address(0) || s.feed == address(0)) {
                console2.log("[basket] skip (unset):", s.ticker);
                continue;
            }
            // A stock whose deepest venue is against WETH gets a two-hop route
            // through the bridge; the rest stay single-hop against USDG.
            bytes memory inPath = s.viaWeth
                ? abi.encodePacked(USDG, BRIDGE_FEE_TIER, WETH, s.feeTier, s.token)
                : abi.encodePacked(USDG, s.feeTier, s.token);
            bytes memory outPath = s.viaWeth
                ? abi.encodePacked(s.token, s.feeTier, WETH, BRIDGE_FEE_TIER, USDG)
                : abi.encodePacked(s.token, s.feeTier, USDG);

            adapter.registerStock(
                s.token, s.feed, STOCK_HEARTBEAT, s.weightBps, inPath, outPath
            );
            console2.log(s.viaWeth ? "[basket] registered (via WETH):" : "[basket] registered:", s.ticker);
        }
        console2.log("[basket] total registered:", adapter.stockCount());
    }

    /// @notice Move the un-pooled RWAX out of the deployer wallet and into the
    ///         StrategicReserve.
    ///
    /// @dev    `seedInitialSupply` mints the ENTIRE 1B supply to the governor,
    ///         and BootstrapLP only moves `INITIAL_RWAX_AMOUNT` of it into the
    ///         pool. Whatever is left — 500M with the launch defaults, half the
    ///         supply — otherwise just sits in an EOA. That is the single worst
    ///         thing a token's holder distribution can show, and every holder
    ///         analysis bot flags it within minutes of launch.
    ///
    ///         The StrategicReserve is where it belongs. Its constructor fixes,
    ///         immutably:
    ///           - a 2-day delay between queueing a disbursement and executing it,
    ///           - a 10% -of-balance cap per action,
    ///           - recipients must be CONTRACTS; an EOA is rejected outright,
    ///             so the governor cannot queue it back to their own wallet.
    ///
    ///         Draining it is therefore a long, public, rate-limited sequence
    ///         rather than one transaction — which is the point.
    function _seedReserve() internal {
        if (RESERVE_RWAX_AMOUNT == 0 || STRATEGIC_RESERVE == address(0)) {
            console2.log("[reserve] skipped (RESERVE_RWAX_AMOUNT=0)");
            return;
        }
        uint256 held = IERC20(RWAX).balanceOf(msg.sender);
        require(held >= RESERVE_RWAX_AMOUNT, "not enough RWAX left to seed the reserve");

        IERC20(RWAX).transfer(STRATEGIC_RESERVE, RESERVE_RWAX_AMOUNT);
        StrategicReserve(STRATEGIC_RESERVE).notifyReceive(IERC20(RWAX), RESERVE_RWAX_AMOUNT);
        console2.log("[reserve] RWAX moved to StrategicReserve:", RESERVE_RWAX_AMOUNT);
        console2.log("[reserve] deployer RWAX remaining:", IERC20(RWAX).balanceOf(msg.sender));
    }

    function _seedBuffer() internal {
        if (BUFFER == address(0) || BUFFER_SEED_USDG == 0) {
            console2.log("[buffer] skipped");
            return;
        }
        IERC20(USDG).approve(BUFFER, BUFFER_SEED_USDG);
        Buffer(BUFFER).topUp(BUFFER_SEED_USDG);
        console2.log("[buffer] seeded (USDG native units):", BUFFER_SEED_USDG);
    }

    function _enablePoke() internal {
        if (!ENABLE_POKE || PEG_CONTROLLER == address(0)) {
            console2.log("[peg] poke left DISABLED (enable only once oracles are proven live)");
            return;
        }
        PegController(PEG_CONTROLLER).setPokeEnabled(true);
        console2.log("[peg] poke ENABLED");
    }

    // =========================================================================
    //                                  DATA
    // =========================================================================

    function _basket() internal view returns (Stock[9] memory s) {
        // Fee tiers and routing are the DEEPEST live venue per leg, re-measured
        // across all four tiers against both USDG and WETH on 2026-08-30.
        // Quote-side depth, in USD:
        //
        //   SPY    USDG@500  43k   WETH@500  259k   -> route via WETH (6x)
        //   QQQ    USDG@3000 26k   WETH@3000 4.6k
        //   AAPL   USDG@3000 101k  WETH@500  6.5k
        //   NVDA   USDG@500  3.1M  WETH@3000 113k
        //   MSFT   USDG@3000 99k   (no WETH pool)
        //   GOOGL  USDG@500  47k   (no WETH pool)   -> was configured @3000 = 8k
        //   TSLA   USDG@3000 88k   WETH@3000 2.2k
        //   SLV    USDG@3000 68k   (no WETH pool)   -> was configured @10000 = 7.5k
        //   SGOV   USDG@3000 7.3k  (no WETH pool)   -> thin; size rebalances small
        //
        // Re-measure before any large rebalance; these move.
        s[0] = Stock(vm.envOr("STOCK_SPY",   address(0)), vm.envOr("FEED_SPY",   address(0)),  500,  2200, "SPY",   true);
        s[1] = Stock(vm.envOr("STOCK_QQQ",   address(0)), vm.envOr("FEED_QQQ",   address(0)), 3000,  1600, "QQQ",   false);
        s[2] = Stock(vm.envOr("STOCK_AAPL",  address(0)), vm.envOr("FEED_AAPL",  address(0)), 3000,  1200, "AAPL",  false);
        s[3] = Stock(vm.envOr("STOCK_NVDA",  address(0)), vm.envOr("FEED_NVDA",  address(0)),  500,  1200, "NVDA",  false);
        s[4] = Stock(vm.envOr("STOCK_MSFT",  address(0)), vm.envOr("FEED_MSFT",  address(0)), 3000,  1000, "MSFT",  false);
        s[5] = Stock(vm.envOr("STOCK_GOOGL", address(0)), vm.envOr("FEED_GOOGL", address(0)),  500,   800, "GOOGL", false);
        s[6] = Stock(vm.envOr("STOCK_TSLA",  address(0)), vm.envOr("FEED_TSLA",  address(0)), 3000,   800, "TSLA",  false);
        s[7] = Stock(vm.envOr("STOCK_SLV",   address(0)), vm.envOr("FEED_SLV",   address(0)), 3000,   600, "SLV",   false);
        s[8] = Stock(vm.envOr("STOCK_SGOV",  address(0)), vm.envOr("FEED_SGOV",  address(0)), 3000,   600, "SGOV",  false);
    }

    /// @dev Pack a single-hop Uniswap V3 path: 20-byte tokenIn | 3-byte fee | 20-byte tokenOut.
    function _path(address tokenIn, uint24 fee, address tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(tokenIn, fee, tokenOut);
    }

    // =========================================================================

    function _readEnv() internal {
        DEPLOYMENT_JSON    = vm.envString("DEPLOYMENT_JSON");
        UNISWAP_V3_FACTORY = vm.envAddress("UNISWAP_V3_FACTORY");
        LAUNCH_FEE_TIER    = uint24(vm.envOr("LP_FEE_TIER", uint256(3000)));
        BRIDGE_FEE_TIER    = uint24(vm.envOr("BRIDGE_FEE_TIER", uint256(100)));
        TWAP_CARDINALITY   = uint16(vm.envOr("TWAP_CARDINALITY", uint256(120)));
        // 45 min: long enough to survive a quiet stretch during regular trading
        // hours, short enough that the basket freezes overnight and at weekends
        // when the equity feeds stop publishing.
        STOCK_HEARTBEAT    = uint32(vm.envOr("STOCK_HEARTBEAT", uint256(2700)));
        BUFFER_SEED_USDG   = vm.envOr("BUFFER_SEED_USDG", uint256(0));
        RESERVE_RWAX_AMOUNT= vm.envOr("RESERVE_RWAX_AMOUNT", uint256(0));
        ENABLE_POKE        = vm.envOr("ENABLE_POKE", false);
    }

    function _readDeployments() internal {
        string memory j = vm.readFile(DEPLOYMENT_JSON);
        USDG           = vm.parseJsonAddress(j, ".usdg");
        RWAX           = vm.parseJsonAddress(j, ".rwax");
        NAV_ORACLE     = vm.parseJsonAddress(j, ".navOracle");
        TWAP_PROVIDER  = vm.parseJsonAddress(j, ".twapProvider");
        STOCK_BASKET   = vm.parseJsonAddress(j, ".stockBasketAdapter");
        PEG_CONTROLLER = vm.parseJsonAddress(j, ".pegController");
        JUNIOR_ATM     = vm.parseJsonAddress(j, ".juniorATM");
        BUFFER         = vm.parseJsonAddress(j, ".buffer");
        WETH           = vm.parseJsonAddress(j, ".weth");
        RWAX_ZAPPER    = vm.parseJsonAddress(j, ".zapper");
        USDR_ZAPPER    = vm.parseJsonAddress(j, ".usdrZapper");
        STRATEGIC_RESERVE = vm.parseJsonAddress(j, ".strategicReserve");
        require(RWAX != address(0), "rwax missing from deployment json");
        require(USDG != address(0), "usdg missing from deployment json");
        require(WETH != address(0), "weth missing from deployment json");
    }
}
