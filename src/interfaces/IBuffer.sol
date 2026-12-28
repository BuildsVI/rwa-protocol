// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

interface IBuffer {
    /// @notice Underlying USD-stable asset (USDC or sDAI).
    function reserveAsset() external view returns (address);

    /// @notice Current reserve balance in `reserveAsset` units.
    function balance() external view returns (uint256);

    /// @notice Months of senior dividend that the buffer can cover at the
    ///         current `targetDividendBps`. Multiplied by 100 (e.g. 2850 = 28.5 months).
    function monthsOfCoverX100() external view returns (uint256);

    /// @notice Target months of coverage (e.g. 12 → buffer should hold 12 months of dividend).
    function targetMonths() external view returns (uint16);

    /// @notice Drain `amount` of `reserveAsset` to `to`. Restricted to YieldDistributor.
    function drain(uint256 amount, address to) external;

    /// @notice Top-up via direct deposit (any caller).
    function topUp(uint256 amount) external;

    event Drained(address indexed to, uint256 amount);
    event ToppedUp(address indexed from, uint256 amount);
    event TargetMonthsUpdated(uint16 oldM, uint16 newM);
}
