// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}             from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata}     from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20}          from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}    from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRWAX}              from "../interfaces/IRWAX.sol";
import {IUSDR}              from "../interfaces/IUSDR.sol";
import {IsUSDR}             from "../interfaces/IsUSDR.sol";
import {ITreasury}          from "../interfaces/ITreasury.sol";
import {IYieldDistributor}  from "../interfaces/IYieldDistributor.sol";
import {IPegController}     from "../interfaces/IPegController.sol";
import {IBuffer}            from "../interfaces/IBuffer.sol";
import {INAVOracle}         from "../interfaces/INAVOracle.sol";
import {Errors}             from "../lib/Errors.sol";

/// @title  YieldDistributor
/// @notice Receives USDG (from Treasury.harvest or JuniorATM subsidy), mints
///         USDR against it via the Treasury at par, and drops the USDR into
///         sUSDR as a linear vest. Enforces the DYNAMIC DIVIDEND CAP: pays at
///         most `capBps × USDR.totalSupply()` per rolling year.
/// @dev    Also honours the NAVOracle circuit breaker (usdg-depeg, equity
///         market closed, RV below floor). If the breaker is tripped, USDG is
///         spilled to the Buffer instead of minted — dividend defers cleanly
///         instead of exposing the vault to bad prices.
contract YieldDistributor is IYieldDistributor, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 internal constant WAD  = 1e18;
    uint256 internal constant YEAR = 365 days;

    IRWAX  public immutable rwax;
    IERC20 public immutable usdg;
    uint8  public immutable usdgDecimals;
    uint256 internal immutable _usdgUnit; // 10 ** usdgDecimals

    uint256 public override totalDistributed;
    uint64  public override lastDropAt;

    /// @dev Tracks dividend paid in the current rolling year window (in USDG-native).
    uint256 public paidThisYearUsdg;
    uint64  public yearStart;

    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(address rwax_, address usdg_) {
        if (rwax_ == address(0) || usdg_ == address(0)) revert Errors.ZeroAddress();
        rwax      = IRWAX(rwax_);
        usdg      = IERC20(usdg_);
        usdgDecimals = IERC20Metadata(usdg_).decimals();
        _usdgUnit    = 10 ** usdgDecimals;
        yearStart = uint64(block.timestamp);
    }

    /// @notice Push USDG into the distributor. Behaviour:
    ///           1. If circuit breaker is tripped → spill to Buffer.
    ///           2. Cap the amount actually distributed by the dynamic
    ///              dividend cap.
    ///           3. Mint USDR at par against the capped USDG via primary
    ///              mint pathway (distributor is pre-whitelisted).
    ///           4. Hand USDR to sUSDR.dropYield() for linear vesting.
    ///           5. Spill the uncapped remainder into the Buffer.
    function push(uint256 usdgAmount) external nonReentrant {
        if (usdgAmount == 0) revert Errors.ZeroAmount();

        // Pull USDG from caller if not already funded.
        uint256 bal = usdg.balanceOf(address(this));
        if (bal < usdgAmount) {
            uint256 missing = usdgAmount - bal;
            usdg.safeTransferFrom(msg.sender, address(this), missing);
        }

        // ---- Circuit breaker check (fail-safe deferral) ---------------------
        // If NAV oracle deems the system unhealthy, we do NOT mint senior;
        // we simply route USDG to Buffer so it accrues as coverage instead of
        // paying dividend into a broken pricing regime.
        try INAVOracle(rwax.navOracle()).assertHealthy() {
            // proceed
        } catch {
            _spillToBuffer(usdgAmount, "CIRCUIT_BREAKER");
            return;
        }

        // ---- Dynamic dividend cap enforcement ------------------------------
        IPegController peg = IPegController(rwax.pegController());
        uint16 capBps = peg.dynamicCapBps();
        if (capBps == 0) {
            _spillToBuffer(usdgAmount, "CAP_ZERO");
            return;
        }

        // Year rollover.
        if (block.timestamp >= yearStart + YEAR) {
            yearStart = uint64(block.timestamp);
            paidThisYearUsdg = 0;
        }

        // Annual cap in USDR (1e18 par) = capBps * USDR.totalSupply() / 10_000.
        uint256 usdrSupply = IERC20(rwax.usdr()).totalSupply();
        uint256 annualUsdCap18 = (usdrSupply * capBps) / 10_000;
        // Convert 1e18-USD → USDG-native.
        uint256 annualUsdgCap = _fromUsd18(annualUsdCap18);

        uint256 remainingCap = annualUsdgCap > paidThisYearUsdg ? annualUsdgCap - paidThisYearUsdg : 0;
        uint256 toDistribute = usdgAmount > remainingCap ? remainingCap : usdgAmount;
        uint256 toBuffer     = usdgAmount - toDistribute;

        if (toDistribute > 0) {
            paidThisYearUsdg += toDistribute;
            _mintUsdrAndDrop(toDistribute);
        }
        if (toBuffer > 0) {
            _spillToBuffer(toBuffer, "CAP_HIT");
        }

        totalDistributed += toDistribute;
        lastDropAt        = uint64(block.timestamp);
    }

    /// @notice Draw USDG out of the Buffer and pay it to the senior tranche as
    ///         dividend. This is the ONLY exit path for buffer capital, and it
    ///         is what makes the Buffer a smoothing reserve rather than a
    ///         one-way sink: yield spills in when the protocol over-earns or a
    ///         breaker trips, and is drawn back out to keep the senior rate
    ///         steady when base yield falls short.
    /// @dev    Governor-gated, and still subject to both the circuit breaker
    ///         and the dynamic dividend cap — the draw simply routes through
    ///         the same accounting `push()` uses. Reverts if the breaker is
    ///         tripped rather than round-tripping the USDG back into the
    ///         Buffer it just came from.
    function drawFromBuffer(uint256 usdgAmount) external nonReentrant onlyGovernor {
        if (usdgAmount == 0) revert Errors.ZeroAmount();

        address buf = rwax.buffer();
        if (buf == address(0)) revert Errors.NotInitialized();
        if (IBuffer(buf).reserveAsset() != address(usdg)) revert Errors.InvalidConfig();

        // Breaker must be healthy: minting senior against a broken pricing
        // regime is exactly what the spill was protecting against.
        INAVOracle(rwax.navOracle()).assertHealthy();

        IPegController peg = IPegController(rwax.pegController());
        uint16 capBps = peg.dynamicCapBps();
        if (capBps == 0) revert Errors.InvalidConfig();

        if (block.timestamp >= yearStart + YEAR) {
            yearStart = uint64(block.timestamp);
            paidThisYearUsdg = 0;
        }

        uint256 usdrSupply = IERC20(rwax.usdr()).totalSupply();
        uint256 annualUsdgCap = _fromUsd18((usdrSupply * capBps) / 10_000);
        uint256 remainingCap = annualUsdgCap > paidThisYearUsdg ? annualUsdgCap - paidThisYearUsdg : 0;
        if (usdgAmount > remainingCap) revert Errors.MintCapExceeded();

        // Pull the reserve into this contract, then route it as normal yield.
        IBuffer(buf).drain(usdgAmount, address(this));

        paidThisYearUsdg += usdgAmount;
        _mintUsdrAndDrop(usdgAmount);

        totalDistributed += usdgAmount;
        lastDropAt        = uint64(block.timestamp);
        emit BufferDrawn(usdgAmount);
    }

    event BufferDrawn(uint256 usdgAmount);

    // ---- Internals ---------------------------------------------------------

    function _mintUsdrAndDrop(uint256 usdgAmount) internal {
        IUSDR  senior = IUSDR(rwax.usdr());

        // Distributor is pre-whitelisted in USDR by the factory.
        usdg.forceApprove(address(senior), usdgAmount);
        // USDR.mint pulls USDG from us and forwards to Treasury.
        uint256 usdrOut = senior.mint(usdgAmount, 0, address(this));

        // Forward USDR to sUSDR vault and start vesting.
        IsUSDR vault = IsUSDR(rwax.sUSDR());
        IERC20(address(senior)).forceApprove(address(vault), usdrOut);
        vault.dropYield(usdrOut);

        emit YieldRouted(usdgAmount, usdrOut);
    }

    function _spillToBuffer(uint256 usdgAmount, string memory reason) internal {
        address buf = rwax.buffer();
        if (buf == address(0)) {
            // If no buffer, park in Treasury as idle collateral.
            usdg.safeTransfer(rwax.treasury(), usdgAmount);
        } else {
            // If Buffer's reserveAsset is USDG, it accepts directly via topUp.
            // We check the underlying to avoid pushing wrong asset.
            address reserve = IBuffer(buf).reserveAsset();
            if (reserve == address(usdg)) {
                usdg.forceApprove(buf, usdgAmount);
                IBuffer(buf).topUp(usdgAmount);
            } else {
                // Different reserve: park in Treasury; governor migrates later.
                usdg.safeTransfer(rwax.treasury(), usdgAmount);
            }
        }
        emit YieldSpilled(usdgAmount, reason);
    }

    /// @dev Convert 1e18-USD → USDG-native units.
    function _fromUsd18(uint256 usd18) internal view returns (uint256) {
        if (usdgDecimals == 18) return usd18;
        if (usdgDecimals <  18) return usd18 / (10 ** (18 - usdgDecimals));
        return usd18 * (10 ** (usdgDecimals - 18));
    }
}
