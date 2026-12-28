// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {ERC4626}          from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {ERC20}            from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20}           from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626}         from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {SafeERC20}        from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}  from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRWAX}    from "../interfaces/IRWAX.sol";
import {IsUSDR}   from "../interfaces/IsUSDR.sol";
import {Errors}   from "../lib/Errors.sol";

/// @title  sUSDR — Senior Savings Vault (ERC-4626 over USDR)
/// @notice Users deposit USDR, receive sUSDR shares that appreciate as the
///         YieldDistributor drops yield. Exit via `cooldown()` → wait
///         `cooldownPeriod` → `claim()`, at a frozen share price. This
///         removes JIT-sandwich exit on yield drops.
/// @dev    Linear yield vesting: `dropYield(amount)` adds USDR to the vault
///         but exposes it to depositors linearly over `vestingPeriod`.
contract sUSDR is ERC4626, IsUSDR, ReentrancyGuard {
    using SafeERC20 for IERC20;

    IRWAX public immutable rwax;

    // ---- Cooldown unstake --------------------------------------------------
    struct Ticket {
        address owner;
        uint128 assets;
        uint64  readyAt;
        bool    claimed;
    }
    mapping(uint256 => Ticket) private _tickets;
    uint256 public nextTicketId = 1;

    /// @notice USDR reserved by unclaimed cooldown tickets. These assets have
    ///         already had their shares burned, so they no longer belong to
    ///         remaining shareholders and MUST be excluded from `totalAssets()`.
    ///         Without this, a `cooldown()` would inflate the share price for
    ///         everyone else until the ticket is claimed, and a later
    ///         `redeem()` could drain the USDR that backs an open ticket.
    uint256 public reservedForTickets;

    uint64 public cooldownPeriod;
    uint64 public constant MAX_COOLDOWN = 30 days;

    // ---- Linear yield vesting ---------------------------------------------
    uint64 public vestingPeriod;
    uint64 public constant MAX_VESTING = 60 days;

    uint256 public unvested;
    uint64  public vestStart;
    uint64  public vestEnd;

    // ---- Strict mode ------------------------------------------------------
    bool public strictMode;

    // ---- Modifiers --------------------------------------------------------
    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    modifier onlyDistributor() {
        if (msg.sender != rwax.yieldDistributor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(
        string memory name_,
        string memory symbol_,
        address rwax_,
        IERC20 underlyingUsdr,
        uint64 cooldown_,
        uint64 vesting_
    )
        ERC4626(underlyingUsdr)
        ERC20(name_, symbol_)
    {
        if (rwax_ == address(0)) revert Errors.ZeroAddress();
        if (cooldown_ > MAX_COOLDOWN) revert Errors.InvalidConfig();
        if (vesting_  > MAX_VESTING)  revert Errors.InvalidConfig();
        rwax = IRWAX(rwax_);
        cooldownPeriod = cooldown_;
        vestingPeriod  = vesting_;
    }

    // ---- ERC4626 overrides ------------------------------------------------

    function totalAssets() public view override(ERC4626, IERC4626) returns (uint256) {
        uint256 raw = IERC20(asset()).balanceOf(address(this));
        uint256 excluded = _currentlyUnvested() + reservedForTickets;
        return raw > excluded ? raw - excluded : 0;
    }

    function _currentlyUnvested() internal view returns (uint256) {
        if (unvested == 0 || block.timestamp >= vestEnd) return 0;
        if (block.timestamp <= vestStart) return unvested;
        uint256 elapsed = block.timestamp - vestStart;
        uint256 span    = vestEnd - vestStart;
        return unvested - (unvested * elapsed) / span;
    }

    function setStrictMode(bool s) external onlyGovernor { strictMode = s; }

    function withdraw(uint256 assets, address receiver, address owner) public override(ERC4626, IERC4626) returns (uint256) {
        if (strictMode) revert Errors.CooldownNotStarted();
        return super.withdraw(assets, receiver, owner);
    }
    function redeem(uint256 shares, address receiver, address owner) public override(ERC4626, IERC4626) returns (uint256) {
        if (strictMode) revert Errors.CooldownNotStarted();
        return super.redeem(shares, receiver, owner);
    }

    // ---- Cooldown unstake (preferred exit) --------------------------------

    function cooldown(uint256 shares) external nonReentrant returns (uint256 ticketId) {
        if (shares == 0) revert Errors.ZeroAmount();
        uint256 assets = previewRedeem(shares);
        _burn(msg.sender, shares);
        // Reserve the assets so they stop backing the remaining shares.
        reservedForTickets += assets;
        ticketId = nextTicketId++;
        _tickets[ticketId] = Ticket({
            owner:   msg.sender,
            assets:  uint128(assets),
            readyAt: uint64(block.timestamp + cooldownPeriod),
            claimed: false
        });
        emit CooldownStarted(msg.sender, ticketId, shares, assets, uint64(block.timestamp + cooldownPeriod));
    }

    function claim(uint256 ticketId, address receiver) external nonReentrant returns (uint256 assets) {
        Ticket storage t = _tickets[ticketId];
        if (t.owner != msg.sender) revert Errors.TicketNotOwned();
        if (t.claimed) revert Errors.TicketAlreadyClaimed();
        if (block.timestamp < t.readyAt) revert Errors.CooldownActive(t.readyAt);
        t.claimed = true;
        assets = t.assets;
        reservedForTickets -= assets;
        IERC20(asset()).safeTransfer(receiver, assets);
        emit Claimed(msg.sender, ticketId, assets, receiver);
    }

    function ticket(uint256 ticketId) external view returns (TicketView memory) {
        Ticket memory t = _tickets[ticketId];
        return TicketView({owner: t.owner, assets: t.assets, readyAt: t.readyAt, claimed: t.claimed});
    }

    // ---- Yield drop -------------------------------------------------------

    function dropYield(uint256 amount) external onlyDistributor {
        if (amount == 0) revert Errors.ZeroAmount();
        IERC20(asset()).safeTransferFrom(msg.sender, address(this), amount);
        uint256 stillLocked = _currentlyUnvested();
        unvested  = stillLocked + amount;
        vestStart = uint64(block.timestamp);
        vestEnd   = uint64(block.timestamp + vestingPeriod);
        emit YieldDropped(amount, vestEnd);
    }

    // ---- Admin ------------------------------------------------------------

    function setCooldownPeriod(uint64 newPeriod) external onlyGovernor {
        if (newPeriod > MAX_COOLDOWN) revert Errors.InvalidConfig();
        emit CooldownPeriodUpdated(cooldownPeriod, newPeriod);
        cooldownPeriod = newPeriod;
    }

    function setVestingPeriod(uint64 newPeriod) external onlyGovernor {
        if (newPeriod > MAX_VESTING) revert Errors.InvalidConfig();
        emit VestingPeriodUpdated(vestingPeriod, newPeriod);
        vestingPeriod = newPeriod;
    }
}
