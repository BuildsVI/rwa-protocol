// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @title  ITreasury
/// @notice USDG-denominated treasury of the RWA protocol on Robinhood Chain.
///         Since USDG is USD-pegged 1:1 (Paxos-issued), the accounting is much
///         simpler than an ETH-collateralized system: no cross-asset oracle
///         needed for the base collateral. If yield adapters hold non-USDG
///         assets (e.g. a StockBasketAdapter), each adapter reports its
///         USDG-equivalent value via `totalAssets()`.
interface ITreasury {
    // ---- Accounting --------------------------------------------------------

    /// @notice Total USDG-equivalent value across all adapters + idle balance.
    function totalCollateralValue() external view returns (uint256);

    /// @notice Total liabilities owed to the senior tranche, in USDG.
    ///         Computed as `USDR.totalSupply()` (each USDR represents 1 USDG at par).
    function totalSeniorLiabilities() external view returns (uint256);

    /// @notice Net asset value attributable to the junior (RWAX) tranche.
    ///         Clamped to 0 when treasury is underwater.
    function juniorNAV() external view returns (uint256);

    /// @notice Per-USDR redemption value in USD (1e18 precision). Always ≤ 1e18
    ///         (par). When underwater, seniors share the loss pro-rata AFTER
    ///         the junior is fully wiped.
    function redemptionValue() external view returns (uint256);

    // ---- Treasury management (restricted to governor / strategist) ---------

    function addAdapter(address adapter, uint256 weightBps) external;
    function removeAdapter(address adapter) external;
    function rebalance(address adapter, uint256 targetAssets) external;

    /// @notice Pull USDG. Callable by USDR redeemer, YieldDistributor, JuniorATM.
    function pull(address to, uint256 amount) external;

    /// @notice Push USDG in (permissionless donations).
    function pushUSDG(uint256 amount) external;

    /// @notice Harvest yield above (HWM + senior liabilities) and stream it
    ///         to the YieldDistributor. Returns amount sent (in USDG).
    function harvest() external returns (uint256);

    // ---- Events ------------------------------------------------------------
    event AdapterAdded(address indexed adapter, uint256 weightBps);
    event AdapterRemoved(address indexed adapter);
    event Rebalanced(address indexed adapter, uint256 targetAssets, uint256 movedAssets);
    event Harvested(uint256 gross, uint256 perfFee, uint256 toDistributor);
    event Pulled(address indexed to, uint256 amount);
    event Pushed(address indexed from, uint256 amount);
    event PerformanceFeeUpdated(uint256 oldBps, uint256 newBps);
}
