// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata}    from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRWAX}              from "../interfaces/IRWAX.sol";
import {IBuffer}            from "../interfaces/IBuffer.sol";
import {IPegController}     from "../interfaces/IPegController.sol";
import {Errors}             from "../lib/Errors.sol";

/// @title  Buffer
/// @notice USD-stable reserve (USDG on Robinhood Chain) sized to cover
///         ≥N months of senior dividend at the current `targetDividendBps`.
///         Drainable only by the YieldDistributor.
/// @dev    Denominated in USDG (the Paxos-issued native stablecoin on
///         Robinhood Chain). Reads `usdr()` supply from RWAX registry to
///         estimate annual dividend cost.
contract Buffer is IBuffer, ReentrancyGuard {
    using SafeERC20 for IERC20;

    IRWAX  public immutable rwax;
    IERC20 public immutable reserve;

    uint16 public override targetMonths;
    uint8  public immutable reserveDecimals;

    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    modifier onlyDistributor() {
        if (msg.sender != rwax.yieldDistributor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(address rwax_, address reserve_, uint16 targetMonths_) {
        if (rwax_ == address(0) || reserve_ == address(0)) revert Errors.ZeroAddress();
        rwax = IRWAX(rwax_);
        reserve = IERC20(reserve_);
        targetMonths = targetMonths_;
        reserveDecimals = IERC20Metadata(reserve_).decimals();
    }

    function reserveAsset() external view returns (address) { return address(reserve); }

    function balance() public view returns (uint256) {
        return reserve.balanceOf(address(this));
    }

    /// @notice Months × 100 of senior dividend currently covered by the
    ///         buffer at the *current* target dividend rate. Returns ∞ if
    ///         dividend rate is 0 (cap-locked).
    /// @dev    Uses USDR.totalSupply() as par-USD notional (USDR is 1e18-scaled
    ///         and pegged to $1 par). Monthly dividend = supply * bps / 10_000 / 12.
    function monthsOfCoverX100() public view returns (uint256) {
        IPegController peg = IPegController(rwax.pegController());
        uint16 div = peg.targetDividendBps();
        if (div == 0) return type(uint256).max; // ∞ cover when paying nothing

        // USDR.totalSupply() in 1e18 = USD par notional.
        uint256 usdrSupply = IERC20(rwax.usdr()).totalSupply();
        uint256 annualUsd1e18 = (usdrSupply * div) / 10_000;
        if (annualUsd1e18 == 0) return type(uint256).max;

        uint256 monthlyUsd1e18 = annualUsd1e18 / 12;
        if (monthlyUsd1e18 == 0) return type(uint256).max;

        // Normalize buffer balance to 1e18 USD.
        uint256 bal = balance();
        uint256 bal1e18;
        if (reserveDecimals == 18) {
            bal1e18 = bal;
        } else if (reserveDecimals < 18) {
            bal1e18 = bal * (10 ** (18 - reserveDecimals));
        } else {
            bal1e18 = bal / (10 ** (reserveDecimals - 18));
        }

        return (bal1e18 * 100) / monthlyUsd1e18;
    }

    function drain(uint256 amount, address to) external nonReentrant onlyDistributor {
        if (to == address(0)) revert Errors.ZeroAddress();
        if (amount == 0) revert Errors.ZeroAmount();
        reserve.safeTransfer(to, amount);
        emit Drained(to, amount);
    }

    function topUp(uint256 amount) external nonReentrant {
        if (amount == 0) revert Errors.ZeroAmount();
        reserve.safeTransferFrom(msg.sender, address(this), amount);
        emit ToppedUp(msg.sender, amount);
    }

    function setTargetMonths(uint16 m) external onlyGovernor {
        emit TargetMonthsUpdated(targetMonths, m);
        targetMonths = m;
    }
}
