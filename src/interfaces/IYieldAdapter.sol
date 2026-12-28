// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @title  IYieldAdapter
/// @notice Pluggable wrapper around an external yield venue (Morpho, stock
///         basket, LST...). Only the Treasury talks to adapters. Base asset
///         is USDG; adapters MUST report `totalAssets()` in USDG-equivalent
///         units so Treasury NAV accounting stays clean.
interface IYieldAdapter {
    /// @notice Underlying accounting asset (USDG).
    function asset() external view returns (address);

    /// @notice USDG-denominated value held by this adapter at the venue.
    ///         Adapters that hold non-USDG assets (e.g. stock tokens) MUST
    ///         quote them via the NAVOracle and return the USDG-equivalent.
    function totalAssets() external view returns (uint256);

    /// @notice Supply `amount` of USDG (already transferred to this adapter).
    function deposit(uint256 amount) external;

    /// @notice Withdraw up to `amount` (in USDG) back to `to`.
    /// @return withdrawn Actual USDG amount withdrawn.
    function withdraw(uint256 amount, address to) external returns (uint256 withdrawn);

    /// @notice Max USDG that can be withdrawn right now (best-effort).
    function maxWithdraw() external view returns (uint256);

    /// @notice Human-readable identifier ("morpho-usdg-steakhouse", "stock-basket-v1"...).
    function name() external view returns (string memory);
}
