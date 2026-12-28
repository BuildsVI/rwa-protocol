// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

interface IPegController {
    /// @notice Current target dividend rate for the senior tranche, in basis
    ///         points of par per year (e.g. 1100 = 11% APR).
    function targetDividendBps() external view returns (uint16);

    /// @notice Dynamic cap on `targetDividendBps`, computed from the base
    ///         yield + buffer carry. The PegController never sets a target
    ///         above this cap.
    function dynamicCapBps() external view returns (uint16);

    /// @notice Run one cycle of peg defense: reads oracle deviations and
    ///         updates levers (dividend, ATM open/close, redemption discount).
    ///         Permissionless; rate-limited (one call per epoch).
    function poke() external;

    /// @notice Last epoch in which poke() executed.
    function lastPokeEpoch() external view returns (uint64);

    /// @notice Epoch length in seconds.
    function epochLength() external view returns (uint64);

    event Poked(uint64 indexed epoch, int256 pegDeviationBps, uint16 newDividendBps, uint16 capBps);
    event LeverArmed(bytes32 indexed lever, bool armed);
}
