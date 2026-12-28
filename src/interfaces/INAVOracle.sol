// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @title  INAVOracle
/// @notice Multi-feed oracle for the USDR/RWAX protocol on Robinhood Chain.
///         Consumes Chainlink Data Feeds for USDG/USD (base collateral) and
///         optional stock-basket feeds when a StockBasketAdapter is in use.
///         Adds a "market hours" concept because tokenized-equity feeds only
///         update 24/5 — during closed hours PegController and JuniorATM
///         must not act.
interface INAVOracle {
    // ---- Core prices (all 1e18) --------------------------------------------

    /// @notice USDG in USD (should be ~1e18). Used as a solvency sanity check.
    function usdgUsd() external view returns (uint256);

    /// @notice TWAP-derived USD price of one RWAX (junior).
    function rwaxUsd() external view returns (uint256);

    /// @notice TWAP-derived USD price of one USDR (senior).
    function usdrUsd() external view returns (uint256);

    /// @notice Per-RWAX NAV in USD (computed from Treasury.juniorNAV()).
    function rwaxNAV() external view returns (uint256);

    /// @notice (rwaxUsd - rwaxNAV) / rwaxNAV in bps, signed.
    function rwaxPremiumBps() external view returns (int256);

    /// @notice (usdrUsd - 1$) / 1$ in bps, signed.
    function usdrPegDeviationBps() external view returns (int256);

    // ---- Market hours (for stock-basket adapter awareness) -----------------

    /// @notice True when ALL configured stock feeds are fresh within their
    ///         heartbeat. False during market-closed windows or feed outages.
    function equityMarketOpen() external view returns (bool);

    /// @notice Total USD value of the current stock basket (via the configured
    ///         StockBasketAdapter, if any). Returns 0 if no basket configured.
    function stockBasketValueUsd() external view returns (uint256);

    // ---- Circuit breaker ---------------------------------------------------

    /// @notice Reverts if any critical feed is stale / out-of-band, or if the
    ///         equity market is closed AND a stock basket is loaded.
    function assertHealthy() external view;

    // ---- Events ------------------------------------------------------------
    event TwapPoolUpdated(address indexed token, address indexed pool);
    event HeartbeatUpdated(uint256 oldHeartbeat, uint256 newHeartbeat);
    event StockBasketAdapterUpdated(address indexed oldAdapter, address indexed newAdapter);
}
