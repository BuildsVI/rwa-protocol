// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

interface IYieldDistributor {
    /// @notice Push USDG yield into the distributor. Enforces the dynamic
    ///         dividend cap, mints USDR at par against the capped USDG via
    ///         Treasury/USDR, and forwards USDR to sUSDR.dropYield() for
    ///         linear vesting. Overflow spills into the Buffer.
    function push(uint256 usdgAmount) external;

    /// @notice Total USDG that has been distributed as yield (cumulative).
    function totalDistributed() external view returns (uint256);

    /// @notice Timestamp of the most recent successful yield drop.
    function lastDropAt() external view returns (uint64);

    event YieldRouted(uint256 usdgIn, uint256 usdrOut);
    event YieldSpilled(uint256 usdgAmount, string reason);
}
