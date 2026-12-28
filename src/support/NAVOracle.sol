// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IRWAX}             from "../interfaces/IRWAX.sol";
import {ITreasury}         from "../interfaces/ITreasury.sol";
import {INAVOracle}        from "../interfaces/INAVOracle.sol";
import {IPriceProvider}    from "../interfaces/IPriceProvider.sol";
import {IAggregatorV3}     from "../interfaces/external/IAggregatorV3.sol";
import {Errors}            from "../lib/Errors.sol";

interface IStockBasketAdapter {
    /// @return valueUsd 1e18-scaled USD value of the basket right now.
    function totalValueUsd() external view returns (uint256 valueUsd);
    /// @return open True if every feed backing the basket is fresh.
    function allFeedsOpen() external view returns (bool open);
}

/// @title  NAVOracle
/// @notice Multi-feed oracle for the USDR/RWAX protocol on Robinhood Chain.
///         - Chainlink USDG/USD feed → base collateral solvency check.
///         - Optional TWAP providers for RWAX and USDR secondary market px.
///         - Optional StockBasketAdapter that carries stock-token feeds and
///           an aggregate "market open" flag. When a basket is configured
///           and the equity market is closed, assertHealthy() reverts to
///           freeze PegController and JuniorATM until reopen.
contract NAVOracle is INAVOracle {
    uint256 internal constant WAD = 1e18;

    IRWAX           public immutable rwax;

    // USDG/USD Chainlink feed (should sit at ~$1). Sanity-check only.
    IAggregatorV3   public usdgUsdFeed;
    uint256         public usdgUsdHeartbeat = 24 hours; // Chainlink stable feeds are slow

    IPriceProvider  public rwaxProvider;
    IPriceProvider  public usdrProvider;

    /// @notice Optional stock basket adapter (address(0) if unused).
    IStockBasketAdapter public stockBasketAdapter;

    /// @notice USD deviation tolerance for USDG (default 100 bps = 1%).
    uint16 public usdgBandBps = 100;

    /// @notice Redemption-value lower band before circuit breaker trips.
    uint16 public rvLowerBandBps = 500; // 5% below par

    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(address rwax_, address usdgUsdFeed_) {
        if (rwax_ == address(0) || usdgUsdFeed_ == address(0)) revert Errors.ZeroAddress();
        rwax        = IRWAX(rwax_);
        usdgUsdFeed = IAggregatorV3(usdgUsdFeed_);
    }

    // ---- Core reads --------------------------------------------------------

    /// @notice USDG in USD (1e18). Returns ~1e18 when healthy.
    function usdgUsd() public view returns (uint256) {
        (, int256 ans,, uint256 updatedAt,) = usdgUsdFeed.latestRoundData();
        if (ans <= 0) revert Errors.PriceOutOfBand(ans);
        if (block.timestamp - updatedAt > usdgUsdHeartbeat) revert Errors.StaleOracle(updatedAt, usdgUsdHeartbeat);
        uint8 d = usdgUsdFeed.decimals();
        if (d == 18) return uint256(ans);
        if (d <  18) return uint256(ans) * (10 ** (18 - d));
        return uint256(ans) / (10 ** (d - 18));
    }

    /// @notice USD price of one RWAX. Falls back to NAV if no TWAP configured.
    function rwaxUsd() public view returns (uint256) {
        if (address(rwaxProvider) == address(0)) return rwaxNAV();
        return rwaxProvider.priceUsd(address(rwax));
    }

    /// @notice USD price of one USDR. Falls back to par ($1) if no TWAP configured.
    function usdrUsd() public view returns (uint256) {
        if (address(usdrProvider) == address(0)) return WAD;
        return usdrProvider.priceUsd(rwax.usdr());
    }

    /// @notice Per-RWAX NAV in USD (1e18).
    ///         NAV = (juniorNAV_usdg + optional basket_usd18) / rwaxSupply.
    ///         juniorNAV is already in USDG native units → normalize to 1e18.
    function rwaxNAV() public view returns (uint256) {
        ITreasury t = ITreasury(rwax.treasury());
        uint256 juniorUsdgNative = t.juniorNAV();

        // Normalize USDG-native to 1e18 USD using Treasury's decimal helper.
        uint8 d = _usdgDecimals();
        uint256 juniorUsd18 = d == 18
            ? juniorUsdgNative
            : (d < 18 ? juniorUsdgNative * (10 ** (18 - d)) : juniorUsdgNative / (10 ** (d - 18)));

        uint256 rwaxSupply = IERC20(address(rwax)).totalSupply();
        if (rwaxSupply == 0) return 0;
        return (juniorUsd18 * WAD) / rwaxSupply;
    }

    function rwaxPremiumBps() external view returns (int256) {
        uint256 nav = rwaxNAV();
        if (nav == 0) return 0;
        uint256 px  = rwaxUsd();
        if (px >= nav) return int256(((px - nav) * 10_000) / nav);
        return -int256(((nav - px) * 10_000) / nav);
    }

    function usdrPegDeviationBps() external view returns (int256) {
        uint256 px = usdrUsd();
        if (px >= WAD) return int256(((px - WAD) * 10_000) / WAD);
        return -int256(((WAD - px) * 10_000) / WAD);
    }

    // ---- Market-hours awareness (equity feed liveness) ---------------------

    function equityMarketOpen() public view returns (bool) {
        if (address(stockBasketAdapter) == address(0)) return true;
        return stockBasketAdapter.allFeedsOpen();
    }

    function stockBasketValueUsd() external view returns (uint256) {
        if (address(stockBasketAdapter) == address(0)) return 0;
        return stockBasketAdapter.totalValueUsd();
    }

    // ---- Circuit breaker ---------------------------------------------------

    function assertHealthy() external view {
        // 1. USDG price sanity (feed liveness).
        uint256 px = usdgUsd();
        uint256 upper = WAD + (WAD * usdgBandBps) / 10_000;
        uint256 lower = WAD - (WAD * usdgBandBps) / 10_000;
        if (px < lower || px > upper) revert Errors.CircuitBreakerTripped("USDG_DEPEG");

        // 2. RV lower band.
        uint256 rv = ITreasury(rwax.treasury()).redemptionValue();
        uint256 rvFloor = WAD - (WAD * rvLowerBandBps) / 10_000;
        if (rv < rvFloor) revert Errors.CircuitBreakerTripped("RV_BELOW_BAND");

        // 3. Equity market open when a basket is loaded.
        if (address(stockBasketAdapter) != address(0)) {
            if (!stockBasketAdapter.allFeedsOpen()) {
                revert Errors.CircuitBreakerTripped("EQUITY_MARKET_CLOSED");
            }
        }
    }

    // ---- Admin ------------------------------------------------------------

    function setRwaxProvider(address p) external onlyGovernor {
        rwaxProvider = IPriceProvider(p);
        emit TwapPoolUpdated(address(rwax), p);
    }

    function setUsdrProvider(address p) external onlyGovernor {
        usdrProvider = IPriceProvider(p);
        emit TwapPoolUpdated(rwax.usdr(), p);
    }

    function setStockBasketAdapter(address a) external onlyGovernor {
        emit StockBasketAdapterUpdated(address(stockBasketAdapter), a);
        stockBasketAdapter = IStockBasketAdapter(a);
    }

    function setUsdgUsdHeartbeat(uint256 newHb) external onlyGovernor {
        emit HeartbeatUpdated(usdgUsdHeartbeat, newHb);
        usdgUsdHeartbeat = newHb;
    }

    function setUsdgBandBps(uint16 bps) external onlyGovernor {
        if (bps > 500) revert Errors.InvalidConfig(); // hard ceiling 5%
        usdgBandBps = bps;
    }

    function setRvLowerBandBps(uint16 bps) external onlyGovernor {
        if (bps > 2_000) revert Errors.InvalidConfig();
        rvLowerBandBps = bps;
    }

    // ---- Internals ---------------------------------------------------------

    function _usdgDecimals() internal view returns (uint8) {
        (bool ok, bytes memory data) = rwax.treasury().staticcall(abi.encodeWithSignature("usdgDecimals()"));
        if (ok && data.length >= 32) return abi.decode(data, (uint8));
        return 6; // sane default
    }
}
