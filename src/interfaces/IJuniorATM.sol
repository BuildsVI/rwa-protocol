// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

interface IJuniorATM {
    /// @notice Run the mNAV engine: if RWAX premium ≥ threshold and rate-limit
    ///         allows, mint RWAX and sell into the AMM for USDG, splitting the
    ///         proceeds between Treasury (accretive) and YieldDistributor
    ///         (senior dividend subsidy). Permissionless trigger; bounded by
    ///         per-epoch cap.
    /// @param  rwaxOutMax  Maximum RWAX to mint this call (clamped by epoch cap).
    /// @param  minUsdgOut  Slippage guard on the AMM sell.
    /// @return usdgProceeds Actual USDG received from selling minted RWAX.
    function execute(uint256 rwaxOutMax, uint256 minUsdgOut) external returns (uint256 usdgProceeds);

    /// @notice Premium threshold in basis points above NAV before the ATM arms.
    function premiumThresholdBps() external view returns (uint16);

    /// @notice Per-epoch RWAX issuance cap (anti-supply-shock).
    function epochIssueCap() external view returns (uint256);

    /// @notice Fraction of proceeds routed to YieldDistributor (rest to Treasury), bps.
    function subsidyShareBps() external view returns (uint16);

    /// @notice Uniswap V3 SwapRouter address.
    function swapRouter() external view returns (address);

    event ATMExecuted(
        uint64  indexed epoch,
        uint256 rwaxMinted,
        uint256 usdgProceeds,
        uint256 toTreasury,
        uint256 toDistributor
    );
    event ParamUpdated(bytes32 indexed key, uint256 oldVal, uint256 newVal);
}
