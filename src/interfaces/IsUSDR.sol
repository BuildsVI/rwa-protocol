// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

interface IsUSDR is IERC4626 {
    // ---- Cooldown unstake (Apyx-style) -------------------------------------

    /// @notice Begin cooldown on `shares`. Burns the shares immediately and
    ///         mints a non-transferable Ticket to msg.sender. After
    ///         `cooldownPeriod` the ticket can be claimed for the underlying
    ///         (USDR), priced at the time-of-cooldown rate (frozen).
    function cooldown(uint256 shares) external returns (uint256 ticketId);

    /// @notice Claim a matured cooldown ticket. Pays USDR to receiver.
    function claim(uint256 ticketId, address receiver) external returns (uint256 assets);

    /// @notice Cooldown period in seconds.
    function cooldownPeriod() external view returns (uint64);

    /// @notice Yield vesting period (linear, applied to incoming yield drops).
    function vestingPeriod() external view returns (uint64);

    // ---- Yield drop --------------------------------------------------------

    /// @notice Called by the YieldDistributor to deposit yield (USDR) and start
    ///         a new linear-vesting stream.
    function dropYield(uint256 amount) external;

    // ---- Views -------------------------------------------------------------
    struct TicketView {
        address owner;
        uint128 assets;   // USDR owed at maturity (priced at cooldown initiation)
        uint64  readyAt;
        bool    claimed;
    }
    function ticket(uint256 ticketId) external view returns (TicketView memory);

    // ---- Admin -------------------------------------------------------------
    function setCooldownPeriod(uint64 newPeriod) external;
    function setVestingPeriod(uint64 newPeriod) external;

    // ---- Events -----------------------------------------------------------
    event CooldownStarted(address indexed user, uint256 indexed ticketId, uint256 shares, uint256 assets, uint64 readyAt);
    event Claimed(address indexed user, uint256 indexed ticketId, uint256 assets, address receiver);
    event YieldDropped(uint256 amount, uint64 vestUntil);
    event CooldownPeriodUpdated(uint64 oldPeriod, uint64 newPeriod);
    event VestingPeriodUpdated(uint64 oldPeriod, uint64 newPeriod);
}
