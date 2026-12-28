// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IWETH9} from "../src/interfaces/external/IWETH9.sol";
import {LiquidityManager, INonfungiblePositionManager}
    from "../src/periphery/LiquidityManager.sol";

interface IUniswapV3FactoryMin {
    function getPool(address t0, address t1, uint24 fee) external view returns (address);
}

interface IUniswapV3PoolMin {
    function slot0()
        external
        view
        returns (
            uint160 sqrtPriceX96,
            int24 tick,
            uint16 observationIndex,
            uint16 observationCardinality,
            uint16 observationCardinalityNext,
            uint8 feeProtocol,
            bool unlocked
        );
    function increaseObservationCardinalityNext(uint16 next) external;
}

interface INPMWithCreate {
    function createAndInitializePoolIfNecessary(
        address token0,
        address token1,
        uint24 fee,
        uint160 sqrtPriceX96
    ) external payable returns (address pool);
}

/// @title BootstrapLP
/// @notice Second-phase deploy script. Runs AFTER Deploy.s.sol has produced
///         deployments/<chainid>.json.
///
///         Creates and seeds the launch Uniswap V3 pool. The quote asset is
///         WETH by default (`QUOTE_TOKEN` overrides), because WETH is what this
///         chain actually trades against — it is one side of ~49% of Robinhood
///         Chain's Uniswap V2 pairs, while USDG is one side of 0.6%. A buyer
///         arriving from a bot, an aggregator or a chart holds ETH, so pairing
///         against WETH is what makes RWAX reachable at all.
///
///         The protocol still accounts in USDG internally. That cost is paid in
///         `Configure.s.sol`, which composes the RWAX price across two hops and
///         sets the multi-hop swap routes the topology requires.
///
///         Steps:
///           1. Read RWAX + StrategicReserve + FeeSplitter + the launch
///              LiquidityManager from the deployments file.
///           2. Sort (RWAX, QUOTE) to (token0, token1).
///           3. Compute sqrtPriceX96 from the desired raw amount ratio.
///              Uniswap prices are in raw token units, so the RWAX(18) /
///              USDG(6) decimal gap needs no special handling here — but it
///              DOES mean the human-readable price is
///              `amountQuote/1e6 ÷ amountRwax/1e18`, which the launch runner
///              prints so the operator can sanity-check before signing.
///           4. createAndInitializePoolIfNecessary, then verify the resulting
///              slot0 price is within tolerance of what we asked for. This is
///              the anti-front-run gate: anyone can create the pool first at a
///              price of their choosing, and seeding into it would hand them
///              the spread.
///           5. Bump observation cardinality so the TWAP is usable later.
///           6. Fund the LiquidityManager and seed the position.
///           7. Sweep V3 rounding dust back to the deployer.
///           8. Append pool + tokenId to the deployments JSON.
///
/// @dev    Ticks come in as env vars. Computing them on-chain needs a full
///         TickMath port with a reverse (price -> tick) log; `script/ticks.js`
///         does it off-chain and `script/launch.sh` pipes the result in.
contract BootstrapLP is Script {
    // ---- Env inputs --------------------------------------------------------
    string  DEPLOYMENT_JSON;
    address QUOTE_TOKEN;
    address UNISWAP_V3_FACTORY;
    address UNISWAP_V3_NPM;
    uint256 INITIAL_QUOTE_AMOUNT;
    uint256 INITIAL_RWAX_AMOUNT;
    uint24  LP_FEE_TIER;
    int24   TICK_LOWER;
    int24   TICK_UPPER;
    uint256 SEED_SLIPPAGE_BPS;
    uint256 SQRT_PRICE_TOLERANCE_BPS;
    uint16  TWAP_CARDINALITY;

    // ---- Derived / loaded --------------------------------------------------
    address RWAX;
    address WETH;
    address LIQUIDITY_MANAGER;

    function run() external {
        _readEnv();
        _readDeployments();

        (address t0, address t1, bool rwaxIsToken0) =
            RWAX < QUOTE_TOKEN ? (RWAX, QUOTE_TOKEN, true) : (QUOTE_TOKEN, RWAX, false);
        console2.log("token0:", t0);
        console2.log("token1:", t1);
        console2.log("rwaxIsToken0:", rwaxIsToken0);

        uint256 amount0Desired = rwaxIsToken0 ? INITIAL_RWAX_AMOUNT : INITIAL_QUOTE_AMOUNT;
        uint256 amount1Desired = rwaxIsToken0 ? INITIAL_QUOTE_AMOUNT : INITIAL_RWAX_AMOUNT;

        uint160 sqrtPriceX96 = _computeSqrtPriceX96(amount0Desired, amount1Desired);
        console2.log("computed sqrtPriceX96:");
        console2.logUint(uint256(sqrtPriceX96));

        vm.startBroadcast();

        // 1. Init pool (no-op if it already exists).
        address pool = INPMWithCreate(UNISWAP_V3_NPM).createAndInitializePoolIfNecessary(
            t0, t1, LP_FEE_TIER, sqrtPriceX96
        );
        console2.log("pool:", pool);

        // 2. Anti-front-run: refuse to seed into a pool someone else opened at
        //    a different price.
        (uint160 actualSqrt, , , , , , ) = IUniswapV3PoolMin(pool).slot0();
        _requireSqrtWithinBand(uint256(actualSqrt), uint256(sqrtPriceX96));
        console2.log("pool actual sqrtPriceX96:");
        console2.logUint(uint256(actualSqrt));

        // 3. Start filling the oracle ring buffer now. A pool ships with
        //    cardinality 1, and the TWAP provider needs >= 2 plus elapsed time
        //    before `observe()` over the window stops reverting. Doing it here
        //    means the window is already maturing while the rest of the launch
        //    runs, rather than starting from zero at Configure time.
        (, , , , uint16 cardinalityNext, , ) = IUniswapV3PoolMin(pool).slot0();
        if (cardinalityNext < TWAP_CARDINALITY) {
            IUniswapV3PoolMin(pool).increaseObservationCardinalityNext(TWAP_CARDINALITY);
            console2.log("observation cardinalityNext requested:", TWAP_CARDINALITY);
        }

        // 4. Fund the LiquidityManager that Deploy.s.sol already created for
        //    this exact pair and fee tier. Reusing it (rather than deploying a
        //    second one) keeps a single canonical LP custodian, so the lock and
        //    the fee route apply to the position that actually holds the
        //    protocol's liquidity.
        LiquidityManager lm = LiquidityManager(LIQUIDITY_MANAGER);
        require(address(lm.token0()) == t0 && address(lm.token1()) == t1, "LM token mismatch");
        require(lm.fee() == LP_FEE_TIER, "LM fee tier mismatch");

        require(IERC20(RWAX).transfer(address(lm), INITIAL_RWAX_AMOUNT), "RWAX transfer failed");

        // The quote side is WETH, but the deployer funds the launch in the
        // chain's native ETH — nobody holds WETH by default. Wrap exactly the
        // shortfall here, so the operator never has to know WETH exists and the
        // phase cannot fail on "transfer amount exceeds balance" after the pool
        // has already been created.
        if (QUOTE_TOKEN == WETH) {
            uint256 held = IERC20(QUOTE_TOKEN).balanceOf(msg.sender);
            if (held < INITIAL_QUOTE_AMOUNT) {
                uint256 short = INITIAL_QUOTE_AMOUNT - held;
                require(msg.sender.balance >= short, "not enough native ETH to wrap for the pool");
                IWETH9(payable(WETH)).deposit{value: short}();
                console2.log("wrapped native ETH into WETH (wei):", short);
            }
        }

        require(
            IERC20(QUOTE_TOKEN).transfer(address(lm), INITIAL_QUOTE_AMOUNT),
            "quote transfer failed"
        );

        // 5. Seed.
        //
        // The mins come from what the RANGE will actually consume, not from the
        // desired amounts. A tick-aligned concentrated range takes all of one
        // token and only part of the other, so deriving the guards from the
        // desired amounts demands ~99% of both and reverts on "Price slippage
        // check" every time. `script/ticks.js` computes the expected split and
        // passes it in; the slippage tolerance then still guards against the
        // pool price having moved between creation and mint.
        uint256 expected0 = vm.envOr("EXPECTED_AMOUNT0", amount0Desired);
        uint256 expected1 = vm.envOr("EXPECTED_AMOUNT1", amount1Desired);
        uint256 a0Min = expected0 - (expected0 * SEED_SLIPPAGE_BPS) / 10_000;
        uint256 a1Min = expected1 - (expected1 * SEED_SLIPPAGE_BPS) / 10_000;

        (uint256 tokenId, uint128 liquidity, uint256 used0, uint256 used1) = lm.seed(
            TICK_LOWER,
            TICK_UPPER,
            amount0Desired,
            amount1Desired,
            a0Min,
            a1Min,
            block.timestamp + 1800
        );
        console2.log("seeded tokenId:", tokenId);
        console2.log("liquidity:");
        console2.logUint(uint256(liquidity));
        console2.log("used0:");
        console2.logUint(used0);
        console2.log("used1:");
        console2.logUint(used1);

        // 6. Sweep V3 rounding dust back out of the LM.
        uint256 dust0 = IERC20(t0).balanceOf(address(lm));
        uint256 dust1 = IERC20(t1).balanceOf(address(lm));
        if (dust0 > 0) lm.rescue(IERC20(t0), lm.owner(), dust0);
        if (dust1 > 0) lm.rescue(IERC20(t1), lm.owner(), dust1);

        vm.stopBroadcast();

        _appendDeployment(pool, tokenId);
    }

    // =========================================================================
    //                            Env helpers
    // =========================================================================

    function _readEnv() internal {
        DEPLOYMENT_JSON          = vm.envString("DEPLOYMENT_JSON");
        UNISWAP_V3_FACTORY       = vm.envAddress("UNISWAP_V3_FACTORY");
        UNISWAP_V3_NPM           = vm.envAddress("UNISWAP_V3_NPM");
        INITIAL_QUOTE_AMOUNT     = vm.envUint("INITIAL_QUOTE_AMOUNT");
        INITIAL_RWAX_AMOUNT      = vm.envUint("INITIAL_RWAX_AMOUNT");
        LP_FEE_TIER              = uint24(vm.envUint("LP_FEE_TIER"));
        TICK_LOWER               = int24(vm.envInt("TICK_LOWER"));
        TICK_UPPER               = int24(vm.envInt("TICK_UPPER"));
        SEED_SLIPPAGE_BPS        = vm.envOr("SEED_SLIPPAGE_BPS", uint256(100));
        SQRT_PRICE_TOLERANCE_BPS = vm.envOr("SQRT_PRICE_TOLERANCE_BPS", uint256(100));
        TWAP_CARDINALITY         = uint16(vm.envOr("TWAP_CARDINALITY", uint256(120)));
        require(TICK_LOWER < TICK_UPPER, "TICK_LOWER >= TICK_UPPER");
    }

    function _readDeployments() internal {
        string memory j = vm.readFile(DEPLOYMENT_JSON);
        RWAX              = vm.parseJsonAddress(j, ".rwax");
        LIQUIDITY_MANAGER = vm.parseJsonAddress(j, ".liquidityManager");
        WETH              = vm.parseJsonAddress(j, ".weth");
        QUOTE_TOKEN       = vm.envOr("QUOTE_TOKEN", WETH);
        require(RWAX != address(0), "rwax addr missing");
        require(LIQUIDITY_MANAGER != address(0), "liquidityManager addr missing");
        require(QUOTE_TOKEN != address(0), "quote token missing");
    }

    function _appendDeployment(address pool, uint256 tokenId) internal {
        // Re-serialize the whole file with the two new keys added. parseJson
        // on a missing key reverts, so every key Deploy.s.sol writes must be
        // listed here — keep these two in sync.
        string memory j = vm.readFile(DEPLOYMENT_JSON);
        string memory obj = "deployment";

        vm.serializeUint(obj,    "chainId",            vm.parseJsonUint(j, ".chainId"));
        vm.serializeAddress(obj, "usdg",               vm.parseJsonAddress(j, ".usdg"));
        vm.serializeAddress(obj, "weth",               vm.parseJsonAddress(j, ".weth"));
        vm.serializeAddress(obj, "rwax",               vm.parseJsonAddress(j, ".rwax"));
        vm.serializeAddress(obj, "usdr",               vm.parseJsonAddress(j, ".usdr"));
        vm.serializeAddress(obj, "sUSDR",              vm.parseJsonAddress(j, ".sUSDR"));
        vm.serializeAddress(obj, "treasury",           vm.parseJsonAddress(j, ".treasury"));
        vm.serializeAddress(obj, "navOracle",          vm.parseJsonAddress(j, ".navOracle"));
        vm.serializeAddress(obj, "buffer",             vm.parseJsonAddress(j, ".buffer"));
        vm.serializeAddress(obj, "yieldAdapter",       vm.parseJsonAddress(j, ".yieldAdapter"));
        vm.serializeAddress(obj, "stockBasketAdapter", vm.parseJsonAddress(j, ".stockBasketAdapter"));
        vm.serializeAddress(obj, "yieldDistributor",   vm.parseJsonAddress(j, ".yieldDistributor"));
        vm.serializeAddress(obj, "pegController",      vm.parseJsonAddress(j, ".pegController"));
        vm.serializeAddress(obj, "juniorATM",          vm.parseJsonAddress(j, ".juniorATM"));
        vm.serializeAddress(obj, "strategicReserve",   vm.parseJsonAddress(j, ".strategicReserve"));
        vm.serializeAddress(obj, "feeSplitter",        vm.parseJsonAddress(j, ".feeSplitter"));
        vm.serializeAddress(obj, "staking",            vm.parseJsonAddress(j, ".staking"));
        vm.serializeAddress(obj, "liquidityManager",   vm.parseJsonAddress(j, ".liquidityManager"));
        vm.serializeAddress(obj, "issuer",             vm.parseJsonAddress(j, ".issuer"));
        vm.serializeAddress(obj, "zapper",             vm.parseJsonAddress(j, ".zapper"));
        vm.serializeAddress(obj, "usdrZapper",         vm.parseJsonAddress(j, ".usdrZapper"));
        vm.serializeAddress(obj, "twapProvider",       vm.parseJsonAddress(j, ".twapProvider"));
        vm.serializeAddress(obj, "poolRwaxQuote",      pool);
        string memory out = vm.serializeUint(obj, "poolTokenId", tokenId);

        vm.writeFile(DEPLOYMENT_JSON, out);
        console2.log("deployment JSON updated at:", DEPLOYMENT_JSON);
    }

    // =========================================================================
    //                            Math helpers
    // =========================================================================

    /// @notice Compute sqrt(amount1 * 2^192 / amount0) as a uint160.
    function _computeSqrtPriceX96(uint256 amount0, uint256 amount1)
        internal
        pure
        returns (uint160)
    {
        require(amount0 > 0 && amount1 > 0, "zero amount");
        uint256 ratioX192 = _mulDiv(amount1, 1 << 192, amount0);
        uint256 s = _sqrt(ratioX192);
        require(s <= type(uint160).max, "sqrtPriceX96 overflow");
        return uint160(s);
    }

    function _sqrt(uint256 x) internal pure returns (uint256 z) {
        if (x == 0) return 0;
        z = x;
        uint256 y = (x >> 1) + 1;
        while (y < z) {
            z = y;
            y = (x / y + y) >> 1;
        }
    }

    function _mulDiv(uint256 a, uint256 b, uint256 denominator)
        internal
        pure
        returns (uint256 result)
    {
        unchecked {
            uint256 prod0;
            uint256 prod1;
            assembly {
                let mm := mulmod(a, b, not(0))
                prod0 := mul(a, b)
                prod1 := sub(sub(mm, prod0), lt(mm, prod0))
            }
            if (prod1 == 0) {
                require(denominator > 0, "mulDiv: div by zero");
                assembly {
                    result := div(prod0, denominator)
                }
                return result;
            }
            require(denominator > prod1, "mulDiv: overflow");

            uint256 remainder;
            assembly {
                remainder := mulmod(a, b, denominator)
                prod1 := sub(prod1, gt(remainder, prod0))
                prod0 := sub(prod0, remainder)
            }
            uint256 twos = denominator & (~denominator + 1);
            assembly {
                denominator := div(denominator, twos)
                prod0 := div(prod0, twos)
                twos := add(div(sub(0, twos), twos), 1)
            }
            prod0 |= prod1 * twos;
            uint256 inv = (3 * denominator) ^ 2;
            inv *= 2 - denominator * inv;
            inv *= 2 - denominator * inv;
            inv *= 2 - denominator * inv;
            inv *= 2 - denominator * inv;
            inv *= 2 - denominator * inv;
            inv *= 2 - denominator * inv;
            result = prod0 * inv;
        }
    }

    function _requireSqrtWithinBand(uint256 actual, uint256 expected) internal view {
        uint256 diff = actual > expected ? actual - expected : expected - actual;
        uint256 devBps = (diff * 10_000) / expected;
        require(devBps <= SQRT_PRICE_TOLERANCE_BPS, "pool price outside tolerance band");
    }
}
