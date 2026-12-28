// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IRWAX}             from "../interfaces/IRWAX.sol";
import {ITreasury}         from "../interfaces/ITreasury.sol";
import {INAVOracle}        from "../interfaces/INAVOracle.sol";
import {IPegController}    from "../interfaces/IPegController.sol";
import {IBuffer}           from "../interfaces/IBuffer.sol";
import {Errors}            from "../lib/Errors.sol";

/// @title  PegController
/// @notice Implements the THREE-LEVER peg defense for USDR:
///           (1) `targetDividendBps`: rate paid to sUSDR holders, capped by
///               `dynamicCapBps` (base yield + buffer carry). Raised when
///               USDR trades below par, lowered when it trades above.
///           (2) `atPar` flags: at-par mint (when USDR < par) / at-par redeem
///               (when USDR > par) windows for whitelisted arbitrageurs.
///           (3) `redemptionPremiumBps`: small redemption premium arbs collect
///               when defending peg from the under-par side.
///
/// @dev    `poke()` is permissionless and rate-limited to one call per
///         `epochLength`. Internally calls `NAVOracle.assertHealthy()` which
///         reverts if:
///           - USDG has depegged
///           - Redemption value has fallen below the lower band
///           - Equity market is closed (any stock feed stale)
///         This means poke NATURALLY FREEZES levers while the equity market
///         is closed — no additional plumbing needed. The last-known dividend
///         rate / at-par windows stay in effect until the market reopens.
contract PegController is IPegController {
    uint16 public constant MAX_DIVIDEND_BPS = 2_000; // 20% APR ceiling, ever
    uint16 public override targetDividendBps;
    uint16 public override dynamicCapBps;
    uint64 public override lastPokeEpoch;
    uint64 public override epochLength;

    // Three-lever state surfaced to other modules / off-chain UI.
    bool public atParMintOpen;     // arbs can mint at par — for USDR < par
    bool public atParRedeemOpen;   // arbs can redeem at par — for USDR > par
    uint16 public redemptionPremiumBps; // extra bps over RV when defending

    /// @notice Global kill-switch for `poke()`. Deployed as `false` so that
    ///         governance can bring the peg engine online only once the NAV
    ///         oracle, USDG feed, and Morpho base-yield estimate have been
    ///         verified live. While disabled, `poke()` reverts with
    ///         `PokeDisabled()` and the ATM / distributor keep operating on
    ///         the last known target/cap. This does NOT block admin setters,
    ///         so governance can still tune parameters offline.
    bool public pokeEnabled;

    IRWAX public immutable rwax;

    // Tuning constants (bps adjustments per epoch).
    uint16 public stepBps = 50;              // 0.5% per epoch dividend nudge
    int16  public lowerHysteresisBps = -10;  // USDR <= 99.9% of par → raise
    int16  public upperHysteresisBps =  10;  // USDR >= 100.1% of par → lower
    int16  public deepDeviationBps   = -50;  // < 99.5% of par → arm atParMint

    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(address rwax_, uint64 epochLength_, uint16 initialTargetBps) {
        if (rwax_ == address(0)) revert Errors.ZeroAddress();
        if (epochLength_ == 0)   revert Errors.InvalidConfig();
        if (initialTargetBps > MAX_DIVIDEND_BPS) revert Errors.InvalidConfig();
        rwax = IRWAX(rwax_);
        epochLength = epochLength_;
        targetDividendBps = initialTargetBps;
        dynamicCapBps     = initialTargetBps; // until first poke
    }

    function poke() external {
        if (!pokeEnabled) revert Errors.PokeDisabled();
        uint64 epochNow = uint64(block.timestamp) / epochLength;
        if (epochNow == lastPokeEpoch) revert Errors.RateLimitHit();
        lastPokeEpoch = epochNow;

        INAVOracle oracle = INAVOracle(rwax.navOracle());
        oracle.assertHealthy(); // breakers can trip here (incl. EQUITY_MARKET_CLOSED)

        int256 dev = oracle.usdrPegDeviationBps();

        // ---- Recompute dynamic cap ----------------------------------------
        uint16 cap = _computeDynamicCap();
        dynamicCapBps = cap;

        // ---- Lever 1: dividend rate ---------------------------------------
        uint16 newTarget = targetDividendBps;
        if (dev <= lowerHysteresisBps) {
            // USDR < par → raise dividend (subject to cap)
            uint256 up = uint256(newTarget) + stepBps;
            newTarget = up > cap ? cap : uint16(up);
        } else if (dev >= upperHysteresisBps) {
            // USDR > par → lower dividend
            newTarget = newTarget > stepBps ? newTarget - stepBps : 0;
        }
        if (newTarget > MAX_DIVIDEND_BPS) newTarget = MAX_DIVIDEND_BPS;
        if (newTarget > cap) newTarget = cap;
        targetDividendBps = newTarget;

        // ---- Lever 2: atPar mint / redeem windows -------------------------
        int256 deepAbs = int256(deepDeviationBps) < 0 ? -int256(deepDeviationBps) : int256(deepDeviationBps);
        bool newAtParMint   = (dev <= int256(deepDeviationBps));
        bool newAtParRedeem = (dev >= deepAbs);
        if (newAtParMint != atParMintOpen) {
            atParMintOpen = newAtParMint;
            emit LeverArmed("AT_PAR_MINT", newAtParMint);
        }
        if (newAtParRedeem != atParRedeemOpen) {
            atParRedeemOpen = newAtParRedeem;
            emit LeverArmed("AT_PAR_REDEEM", newAtParRedeem);
        }

        // ---- Lever 3: redemption premium ----------------------------------
        if (dev <= deepDeviationBps) {
            redemptionPremiumBps = 25; // 0.25% bonus to arbs redeeming discount USDR
        } else {
            redemptionPremiumBps = 0;
        }

        emit Poked(epochNow, dev, newTarget, cap);
    }

    /// @dev Dynamic cap: baseYieldBps (Morpho USDG vault APR estimate) +
    ///      bufferCoverBps (buffer runway bonus). Clamped by MAX.
    uint16 public expectedBaseYieldBps = 700; // 7.0% default (Morpho USDG @ ~7% APY)

    function setExpectedBaseYieldBps(uint16 bps) external onlyGovernor {
        if (bps > 2_000) revert Errors.InvalidConfig();
        expectedBaseYieldBps = bps;
    }

    function setStepBps(uint16 bps) external onlyGovernor {
        if (bps > 200) revert Errors.InvalidConfig();
        stepBps = bps;
    }

    function setHysteresis(int16 lower, int16 upper, int16 deep) external onlyGovernor {
        if (lower > 0 || upper < 0 || deep > lower) revert Errors.InvalidConfig();
        lowerHysteresisBps = lower;
        upperHysteresisBps = upper;
        deepDeviationBps   = deep;
    }

    /// @notice Global kill-switch. Enable once oracles are all healthy in prod.
    event PokeEnabledSet(bool enabled);

    function setPokeEnabled(bool enabled) external onlyGovernor {
        pokeEnabled = enabled;
        emit PokeEnabledSet(enabled);
    }

    function _computeDynamicCap() internal view returns (uint16) {
        IBuffer buf = IBuffer(rwax.buffer());
        uint256 monthsX100 = buf.monthsOfCoverX100();
        uint16 bufferCoverBps;
        if (monthsX100 >= 1200) {            // ≥12 months of cover
            bufferCoverBps = 200;            // +2% headroom
        } else if (monthsX100 >= 600) {      // ≥6 months
            bufferCoverBps = 100;            // +1% headroom
        } else if (monthsX100 >= 300) {      // ≥3 months
            bufferCoverBps = 50;             // +0.5%
        } else {
            bufferCoverBps = 0;
        }
        uint256 raw = uint256(expectedBaseYieldBps) + bufferCoverBps;
        if (raw > MAX_DIVIDEND_BPS) raw = MAX_DIVIDEND_BPS;
        return uint16(raw);
    }
}
