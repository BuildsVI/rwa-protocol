// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @title  Errors
/// @notice Centralized custom errors used across the protocol. Custom errors
///         are cheaper than revert strings and easier to consume from a
///         frontend / monitoring stack.
library Errors {
    // ---- Access / lifecycle -------------------------------------------------
    error NotAuthorized(address caller);
    error NotInitialized();
    error AlreadyInitialized();
    error ZeroAddress();
    error ZeroAmount();
    error Paused();
    error NotPaused();
    error ModuleNotRegistered(bytes32 id);
    error ModuleAlreadyRegistered(bytes32 id);

    // ---- Treasury / accounting ---------------------------------------------
    error InsufficientLiquidity();
    error InsufficientCollateral();
    error VenueDisabled(address venue);
    error CapExceeded(uint256 requested, uint256 cap);
    error InvalidVenueShares();

    // ---- Senior (USDR) ------------------------------------------------------
    error NotWhitelisted(address account);
    error Denylisted(address account);
    error SlippageExceeded(uint256 expected, uint256 actual);
    error MintCapExceeded();
    error RedeemCapExceeded();
    error RedemptionValueOutOfBand(uint256 rv);

    // ---- Savings (sUSDR) ----------------------------------------------------
    error CooldownActive(uint256 readyAt);
    error CooldownNotStarted();
    error TicketNotOwned();
    error TicketAlreadyClaimed();

    // ---- Peg / ATM / Distributor -------------------------------------------
    error PremiumTooLow(int256 premiumBps);
    error PremiumTooHigh(int256 premiumBps);
    error RateLimitHit();
    error DividendCapExceeded(uint256 requestedBps, uint256 capBps);
    error CircuitBreakerTripped(bytes32 reason);
    error PokeDisabled();

    // ---- Oracle -------------------------------------------------------------
    error StaleOracle(uint256 updatedAt, uint256 heartbeat);
    error PriceOutOfBand(int256 price);
    error InvalidConfig();
}
