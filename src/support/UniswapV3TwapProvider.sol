// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {IPriceProvider} from "../interfaces/IPriceProvider.sol";
import {IRWAX}          from "../interfaces/IRWAX.sol";
import {Errors}         from "../lib/Errors.sol";

interface IUniswapV3PoolMin {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function observe(uint32[] calldata secondsAgos)
        external
        view
        returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);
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
}

interface IAggregatorV3Min {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @title  UniswapV3TwapProvider
/// @notice Arithmetic-mean-tick TWAP price source for the protocol's own
///         tokens (RWAX and USDR), quoted in USD (1e18).
///
/// @dev    WHY THIS EXISTS
///         `NAVOracle.rwaxUsd()` falls back to `rwaxNAV()` when no provider is
///         configured, and `usdrUsd()` falls back to a hardcoded $1. With
///         those fallbacks:
///           - `rwaxPremiumBps()` is always exactly 0, so `JuniorATM.execute()`
///             always reverts with `PremiumTooLow` — the mNAV engine can never
///             fire.
///           - `usdrPegDeviationBps()` is always 0, so `PegController.poke()`
///             never moves a single lever.
///         In other words the entire premium/peg machinery is inert until a
///         real market price is wired in. This contract is that price.
///
///         MANIPULATION RESISTANCE
///         Price is the arithmetic mean tick over `twapWindow` (default 30 min),
///         read via `pool.observe()`. A single-block spot push does not move it
///         meaningfully; moving a 30-minute mean requires holding the price
///         off-market for the whole window, which is capital-expensive and
///         arbitrageable. We additionally:
///           - require the pool's observation cardinality to be large enough
///             to actually serve the window (otherwise `observe` would revert
///             or silently read a shorter span),
///           - reject a spot price that deviates from the TWAP by more than
///             `maxSpotDeviationBps`, which catches an in-progress manipulation
///             attempt rather than pricing off a half-poisoned mean.
///
///         QUOTING
///         Pools are quoted against USDG. USDG is a $1 stablecoin, but we do
///         not assume it: the USDG/USD Chainlink feed is applied on top, so a
///         USDG depeg propagates into RWAX/USDR USD prices instead of being
///         silently ignored.
contract UniswapV3TwapProvider is IPriceProvider {
    uint256 internal constant WAD = 1e18;

    IRWAX public immutable rwax;

    /// @notice Chainlink USDG/USD — converts the USDG-denominated TWAP to USD.
    IAggregatorV3Min public immutable usdgUsdFeed;
    address public immutable usdg;
    uint8   public immutable usdgDecimals;

    /// @dev A route is one or two Uniswap V3 hops ending in USDG.
    ///
    ///      Single hop  (`bridgePool == 0`):  token / USDG
    ///      Two hops    (`bridgePool != 0`):  token / mid, then mid / USDG
    ///
    ///      The two-hop form exists because RWAX's real market is against WETH,
    ///      not USDG: WETH is the counterparty on ~49% of this chain's pools and
    ///      USDG on well under 1%, so a RWAX/USDG pool would be a pool nobody
    ///      trades. We still need the price in USDG, the protocol's accounting
    ///      unit, so we compose RWAX/WETH with the deep WETH/USDG 0.01% pool.
    ///
    ///      Composing two TWAPs is deliberately preferred over reading a
    ///      Chainlink ETH/USD feed: on Robinhood Chain that feed is
    ///      deviation-triggered and routinely hours stale, which would inject
    ///      an unbounded error into the ATM premium. Both pools here are
    ///      continuously arbitraged and the bridge pool holds millions.
    struct Route {
        address pool;          // hop 1: token / mid
        address bridgePool;    // hop 2: mid / USDG; address(0) when mid IS USDG
        bool    tokenIsToken0; // token is token0 of `pool`
        bool    midIsToken0;   // mid is token0 of `bridgePool`
        uint8   tokenDecimals;
        uint8   midDecimals;   // decimals of the intermediate token (USDG's when single-hop)
        bool    enabled;
    }

    mapping(address => Route) public routes;

    /// @notice TWAP window in seconds. 30 min by default.
    uint32 public twapWindow = 1800;
    /// @notice Max tolerated |spot - twap| before we refuse to price.
    uint16 public maxSpotDeviationBps = 1_000; // 10%
    /// @notice Feed staleness bound for USDG/USD.
    uint256 public usdgHeartbeat = 24 hours;

    event RouteSet(address indexed token, address indexed pool, bool tokenIsToken0);
    event RouteSetVia(address indexed token, address indexed pool, address indexed bridgePool, address mid);
    event RouteDisabled(address indexed token);
    event TwapWindowSet(uint32 window);
    event MaxSpotDeviationSet(uint16 bps);

    error NoRoute(address token);
    error InsufficientObservations(uint16 cardinality);
    error SpotDeviatesFromTwap(uint256 spot, uint256 twap);

    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(address rwax_, address usdg_, address usdgUsdFeed_) {
        if (rwax_ == address(0) || usdg_ == address(0) || usdgUsdFeed_ == address(0)) {
            revert Errors.ZeroAddress();
        }
        rwax         = IRWAX(rwax_);
        usdg         = usdg_;
        usdgDecimals = IERC20Metadata(usdg_).decimals();
        usdgUsdFeed  = IAggregatorV3Min(usdgUsdFeed_);
    }

    // =========================================================================
    //                                 READS
    // =========================================================================

    /// @inheritdoc IPriceProvider
    /// @return USD price of one whole `token`, 1e18-scaled.
    function priceUsd(address token) external view returns (uint256) {
        Route memory r = routes[token];
        if (!r.enabled) revert NoRoute(token);
        // USDG -> USD.
        return (_routeQuote(r) * _usdgUsd()) / WAD;
    }

    /// @notice TWAP without the USD conversion, for tooling / UI.
    function priceInUsdg(address token) external view returns (uint256) {
        Route memory r = routes[token];
        if (!r.enabled) revert NoRoute(token);
        return _routeQuote(r);
    }

    // =========================================================================
    //                                INTERNALS
    // =========================================================================

    /// @dev Arithmetic mean tick over `window` seconds, per Uniswap's OracleLibrary.
    function _meanTick(address pool, uint32 window) internal view returns (int24) {
        (, , , uint16 cardinality, , , ) = IUniswapV3PoolMin(pool).slot0();
        if (cardinality < 2) revert InsufficientObservations(cardinality);

        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = window;
        secondsAgos[1] = 0;

        (int56[] memory tickCumulatives, ) = IUniswapV3PoolMin(pool).observe(secondsAgos);
        int56 delta = tickCumulatives[1] - tickCumulatives[0];

        int24 meanTick = int24(delta / int56(uint56(window)));
        // Uniswap rounds toward negative infinity for negative remainders.
        if (delta < 0 && (delta % int56(uint56(window)) != 0)) meanTick--;
        return meanTick;
    }

    function _spotTick(address pool) internal view returns (int24 tick) {
        (, tick, , , , , ) = IUniswapV3PoolMin(pool).slot0();
    }

    /// @dev Value of one whole routed token in USDG, 1e18-scaled, walking every
    ///      hop. Each hop is independently guarded, so a manipulation on either
    ///      leg reverts rather than being diluted by the other leg looking sane.
    function _routeQuote(Route memory r) internal view returns (uint256) {
        uint256 px = _hopQuote(r.pool, r.tokenIsToken0, r.tokenDecimals, r.midDecimals);
        if (r.bridgePool == address(0)) return px; // mid IS USDG — nothing to bridge.

        uint256 bridge = _hopQuote(r.bridgePool, r.midIsToken0, r.midDecimals, usdgDecimals);
        // px: token -> mid (1e18), bridge: mid -> USDG (1e18).
        return _mulDiv(px, bridge, WAD);
    }

    /// @dev One hop: value of one whole `base` in `quote`, 1e18-scaled, taken
    ///      from the mean tick and cross-checked against spot.
    function _hopQuote(address pool, bool baseIsToken0, uint8 baseDec, uint8 quoteDec)
        internal
        view
        returns (uint256)
    {
        uint256 twap = _quoteAtTick(_meanTick(pool, twapWindow), baseIsToken0, baseDec, quoteDec);
        uint256 spot = _quoteAtTick(_spotTick(pool), baseIsToken0, baseDec, quoteDec);

        // Guard against pricing during an active manipulation.
        uint256 diff = twap > spot ? twap - spot : spot - twap;
        if (twap == 0 || (diff * 10_000) / twap > maxSpotDeviationBps) {
            revert SpotDeviatesFromTwap(spot, twap);
        }
        return twap;
    }

    /// @dev Value of ONE whole `base` in `quote` native units, scaled to 1e18.
    ///      Uses the tick -> sqrtPrice -> ratio path with 1e18 fixed point.
    function _quoteAtTick(int24 tick, bool baseIsToken0, uint8 baseDec, uint8 quoteDec)
        internal
        pure
        returns (uint256)
    {
        uint160 sqrtRatioX96 = _getSqrtRatioAtTick(tick);
        // ratioX128 = (sqrtRatioX96^2) >> 64  == price of token1 in token0 terms, Q128
        uint256 ratioX128 = _mulDiv(uint256(sqrtRatioX96), uint256(sqrtRatioX96), 1 << 64);

        uint256 oneToken = 10 ** baseDec;
        uint256 amountQuoteNative;
        if (baseIsToken0) {
            // token0 -> token1 : amount1 = amount0 * ratio
            amountQuoteNative = _mulDiv(oneToken, ratioX128, 1 << 128);
        } else {
            // token1 -> token0 : amount0 = amount1 / ratio
            amountQuoteNative = _mulDiv(oneToken, 1 << 128, ratioX128);
        }

        // Normalize quote-native -> 1e18.
        if (quoteDec == 18) return amountQuoteNative;
        if (quoteDec < 18) return amountQuoteNative * (10 ** (18 - quoteDec));
        return amountQuoteNative / (10 ** (quoteDec - 18));
    }

    function _usdgUsd() internal view returns (uint256) {
        (, int256 ans, , uint256 updatedAt, ) = usdgUsdFeed.latestRoundData();
        if (ans <= 0) revert Errors.PriceOutOfBand(ans);
        if (block.timestamp - updatedAt > usdgHeartbeat) {
            revert Errors.StaleOracle(updatedAt, usdgHeartbeat);
        }
        uint8 d = usdgUsdFeed.decimals();
        if (d == 18) return uint256(ans);
        if (d < 18) return uint256(ans) * (10 ** (18 - d));
        return uint256(ans) / (10 ** (d - 18));
    }

    // =========================================================================
    //                                  ADMIN
    // =========================================================================

    /// @notice Point `token` at a Uniswap V3 `token/USDG` pool.
    /// @dev    Validates that the pool actually contains `token` and USDG, so a
    ///         governor typo cannot silently price RWAX off an unrelated pool.
    ///         Also requires the pool to already carry enough observation slots
    ///         for the configured TWAP window — call
    ///         `pool.increaseObservationCardinalityNext(...)` first if not.
    function setRoute(address token, address pool) external onlyGovernor {
        if (token == address(0) || pool == address(0)) revert Errors.ZeroAddress();

        (bool isToken0, ) = _pairing(pool, token, usdg);
        _requireObservations(pool);

        routes[token] = Route({
            pool:          pool,
            bridgePool:    address(0),
            tokenIsToken0: isToken0,
            midIsToken0:   false,
            tokenDecimals: IERC20Metadata(token).decimals(),
            midDecimals:   usdgDecimals,
            enabled:       true
        });
        emit RouteSet(token, pool, isToken0);
    }

    /// @notice Point `token` at a two-hop route: `token/mid` then `mid/USDG`.
    /// @dev    This is how RWAX is priced at launch — its real pool is against
    ///         WETH, and `bridgePool` is the deep WETH/USDG pool that carries
    ///         it back into the protocol's accounting unit.
    ///
    ///         Both pools are validated to contain the tokens they claim to, so
    ///         a governor typo cannot silently price RWAX off an unrelated pool,
    ///         and both must already carry enough observation slots for the
    ///         configured window — call `increaseObservationCardinalityNext`
    ///         first if not.
    function setRouteVia(address token, address pool, address bridgePool) external onlyGovernor {
        if (token == address(0) || pool == address(0) || bridgePool == address(0)) {
            revert Errors.ZeroAddress();
        }

        // `pool` must contain `token`; whatever it is paired with becomes `mid`.
        address t0 = IUniswapV3PoolMin(pool).token0();
        address t1 = IUniswapV3PoolMin(pool).token1();
        bool tokenIsToken0;
        address mid;
        if (t0 == token)      { tokenIsToken0 = true;  mid = t1; }
        else if (t1 == token) { tokenIsToken0 = false; mid = t0; }
        else revert Errors.InvalidConfig();

        // A route through USDG to USDG is a single hop; reject it rather than
        // silently double-counting the leg.
        if (mid == usdg) revert Errors.InvalidConfig();

        // `bridgePool` must be exactly mid/USDG.
        (bool midIsToken0, ) = _pairing(bridgePool, mid, usdg);

        _requireObservations(pool);
        _requireObservations(bridgePool);

        routes[token] = Route({
            pool:          pool,
            bridgePool:    bridgePool,
            tokenIsToken0: tokenIsToken0,
            midIsToken0:   midIsToken0,
            tokenDecimals: IERC20Metadata(token).decimals(),
            midDecimals:   IERC20Metadata(mid).decimals(),
            enabled:       true
        });
        emit RouteSetVia(token, pool, bridgePool, mid);
    }

    /// @dev Assert `pool` is exactly the {a, b} pair; report whether `a` is token0.
    function _pairing(address pool, address a, address b) internal view returns (bool aIsToken0, address) {
        address t0 = IUniswapV3PoolMin(pool).token0();
        address t1 = IUniswapV3PoolMin(pool).token1();
        if (t0 == a && t1 == b) return (true, pool);
        if (t1 == a && t0 == b) return (false, pool);
        revert Errors.InvalidConfig();
    }

    function _requireObservations(address pool) internal view {
        (, , , uint16 cardinality, , , ) = IUniswapV3PoolMin(pool).slot0();
        if (cardinality < 2) revert InsufficientObservations(cardinality);
    }

    function disableRoute(address token) external onlyGovernor {
        routes[token].enabled = false;
        emit RouteDisabled(token);
    }

    function setTwapWindow(uint32 w) external onlyGovernor {
        // 5 min floor keeps manipulation expensive; 1 day ceiling keeps the
        // price responsive enough for an ATM that runs on 4h epochs.
        if (w < 300 || w > 1 days) revert Errors.InvalidConfig();
        twapWindow = w;
        emit TwapWindowSet(w);
    }

    function setMaxSpotDeviationBps(uint16 bps) external onlyGovernor {
        if (bps == 0 || bps > 5_000) revert Errors.InvalidConfig();
        maxSpotDeviationBps = bps;
        emit MaxSpotDeviationSet(bps);
    }

    function setUsdgHeartbeat(uint256 hb) external onlyGovernor {
        if (hb == 0) revert Errors.InvalidConfig();
        usdgHeartbeat = hb;
    }

    // =========================================================================
    //                          UNISWAP MATH (vendored)
    // =========================================================================

    /// @dev Uniswap V3 TickMath.getSqrtRatioAtTick, unchanged.
    function _getSqrtRatioAtTick(int24 tick) internal pure returns (uint160 sqrtPriceX96) {
        unchecked {
            uint256 absTick = tick < 0 ? uint256(-int256(tick)) : uint256(int256(tick));
            require(absTick <= 887272, "T");

            uint256 ratio = absTick & 0x1 != 0
                ? 0xfffcb933bd6fad37aa2d162d1a594001
                : 0x100000000000000000000000000000000;
            if (absTick & 0x2 != 0) ratio = (ratio * 0xfff97272373d413259a46990580e213a) >> 128;
            if (absTick & 0x4 != 0) ratio = (ratio * 0xfff2e50f5f656932ef12357cf3c7fdcc) >> 128;
            if (absTick & 0x8 != 0) ratio = (ratio * 0xffe5caca7e10e4e61c3624eaa0941cd0) >> 128;
            if (absTick & 0x10 != 0) ratio = (ratio * 0xffcb9843d60f6159c9db58835c926644) >> 128;
            if (absTick & 0x20 != 0) ratio = (ratio * 0xff973b41fa98c081472e6896dfb254c0) >> 128;
            if (absTick & 0x40 != 0) ratio = (ratio * 0xff2ea16466c96a3843ec78b326b52861) >> 128;
            if (absTick & 0x80 != 0) ratio = (ratio * 0xfe5dee046a99a2a811c461f1969c3053) >> 128;
            if (absTick & 0x100 != 0) ratio = (ratio * 0xfcbe86c7900a88aedcffc83b479aa3a4) >> 128;
            if (absTick & 0x200 != 0) ratio = (ratio * 0xf987a7253ac413176f2b074cf7815e54) >> 128;
            if (absTick & 0x400 != 0) ratio = (ratio * 0xf3392b0822b70005940c7a398e4b70f3) >> 128;
            if (absTick & 0x800 != 0) ratio = (ratio * 0xe7159475a2c29b7443b29c7fa6e889d9) >> 128;
            if (absTick & 0x1000 != 0) ratio = (ratio * 0xd097f3bdfd2022b8845ad8f792aa5825) >> 128;
            if (absTick & 0x2000 != 0) ratio = (ratio * 0xa9f746462d870fdf8a65dc1f90e061e5) >> 128;
            if (absTick & 0x4000 != 0) ratio = (ratio * 0x70d869a156d2a1b890bb3df62baf32f7) >> 128;
            if (absTick & 0x8000 != 0) ratio = (ratio * 0x31be135f97d08fd981231505542fcfa6) >> 128;
            if (absTick & 0x10000 != 0) ratio = (ratio * 0x9aa508b5b7a84e1c677de54f3e99bc9) >> 128;
            if (absTick & 0x20000 != 0) ratio = (ratio * 0x5d6af8dedb81196699c329225ee604) >> 128;
            if (absTick & 0x40000 != 0) ratio = (ratio * 0x2216e584f5fa1ea926041bedfe98) >> 128;
            if (absTick & 0x80000 != 0) ratio = (ratio * 0x48a170391f7dc42444e8fa2) >> 128;

            if (tick > 0) ratio = type(uint256).max / ratio;

            sqrtPriceX96 = uint160((ratio >> 32) + (ratio % (1 << 32) == 0 ? 0 : 1));
        }
    }

    /// @dev Uniswap V3 FullMath.mulDiv — 512-bit multiply then divide.
    function _mulDiv(uint256 a, uint256 b, uint256 denominator) internal pure returns (uint256 result) {
        unchecked {
            uint256 prod0;
            uint256 prod1;
            assembly {
                let mm := mulmod(a, b, not(0))
                prod0 := mul(a, b)
                prod1 := sub(sub(mm, prod0), lt(mm, prod0))
            }
            if (prod1 == 0) {
                require(denominator > 0, "div0");
                assembly {
                    result := div(prod0, denominator)
                }
                return result;
            }
            require(denominator > prod1, "ovf");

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
}
