// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}          from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20}           from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20}       from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable}         from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step}    from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @title RWAXStaking — Synthetix-style staking rewards for RWAX holders.
/// @notice RWAX is the protocol's junior/equity token. Holding RWAX gives you
///         NAV exposure to the protocol. Staking RWAX into this contract
///         additionally earns you a stream of USDG rewards funded by:
///           - Performance fees from Treasury harvests
///           - A configurable fraction of ATM premium income
///           - Anything else governance routes here via notifyRewardAmount()
///
///         Senior holders (sUSDR) continue to earn the base Morpho USDG yield
///         via the YieldDistributor. RWAX yield is funded by protocol surplus
///         (perf fees, ATM income), so adding this does NOT dilute senior yield.
///
/// @dev    Standard "rewardPerTokenStored" accounting (Synthetix StakingRewards
///         pattern). Used by countless protocols, audit-friendly.
///
///         The staked token uses an internal ERC20 receipt called sRWAX.
///         sRWAX is NON-REBASING — you always get 1 sRWAX per 1 RWAX. Yield
///         accrues as claimable USDG, not as appreciating sRWAX. This keeps
///         the supply of RWAX-claims constant for NAV oracle correctness.
///
///         Note on USDG: USDG has 6 decimals on Robinhood Chain (Paxos-issued).
///         The Synthetix math scales via a 1e18 constant which cancels out
///         internally, so the accounting is decimal-agnostic. `earned()` will
///         return values in USDG's own decimals (6), which is what
///         `safeTransfer` will pay out.
contract RWAXStaking is ERC20, Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ---- Immutables --------------------------------------------------------
    IERC20 public immutable stakingToken; // RWAX
    IERC20 public immutable rewardToken;  // USDG

    // ---- Reward accounting -------------------------------------------------
    address public distributor;           // Allowed to call notifyRewardAmount
    uint256 public rewardsDuration;       // Length of a reward period (e.g. 7d)
    uint256 public periodFinish;          // Timestamp when current period ends
    uint256 public rewardRate;            // Tokens per second (in USDG decimals)
    uint256 public lastUpdateTime;
    uint256 public rewardPerTokenStored;

    mapping(address => uint256) public userRewardPerTokenPaid;
    mapping(address => uint256) public rewards;

    // ---- Events ------------------------------------------------------------
    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);
    event RewardPaid(address indexed user, uint256 amount);
    event RewardAdded(uint256 amount, uint256 newPeriodFinish);
    event DistributorUpdated(address indexed oldD, address indexed newD);
    event RewardsDurationUpdated(uint256 oldD, uint256 newD);

    // ---- Errors ------------------------------------------------------------
    error ZeroAmount();
    error NotDistributor();
    error InsufficientBalance();
    error PeriodActive();
    error RewardTooHigh();
    error ZeroAddress();

    /// @param _stakingToken     RWAX token
    /// @param _rewardToken      USDG token (native Robinhood Chain stablecoin)
    /// @param _owner            Governance / owner
    /// @param _distributor      Contract or EOA allowed to notifyRewardAmount
    /// @param _rewardsDuration  Length of each reward period (0 → default 7 days)
    constructor(
        IERC20 _stakingToken,
        IERC20 _rewardToken,
        address _owner,
        address _distributor,
        uint256 _rewardsDuration
    ) ERC20("Staked RWAX", "sRWAX") Ownable(_owner) {
        if (_distributor == address(0)) revert ZeroAddress();
        stakingToken    = _stakingToken;
        rewardToken     = _rewardToken;
        distributor     = _distributor;
        rewardsDuration = _rewardsDuration == 0 ? 7 days : _rewardsDuration;
    }

    // ---- Modifiers ---------------------------------------------------------
    modifier updateReward(address account) {
        rewardPerTokenStored = rewardPerToken();
        lastUpdateTime       = lastTimeRewardApplicable();
        if (account != address(0)) {
            rewards[account]                = earned(account);
            userRewardPerTokenPaid[account] = rewardPerTokenStored;
        }
        _;
    }

    // =========================================================================
    //                               VIEWS
    // =========================================================================

    function lastTimeRewardApplicable() public view returns (uint256) {
        return block.timestamp < periodFinish ? block.timestamp : periodFinish;
    }

    function rewardPerToken() public view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return rewardPerTokenStored;
        return rewardPerTokenStored +
            ((lastTimeRewardApplicable() - lastUpdateTime) * rewardRate * 1e18) / supply;
    }

    function earned(address account) public view returns (uint256) {
        return (balanceOf(account) * (rewardPerToken() - userRewardPerTokenPaid[account])) / 1e18
               + rewards[account];
    }

    function getRewardForDuration() external view returns (uint256) {
        return rewardRate * rewardsDuration;
    }

    // =========================================================================
    //                              USER ACTIONS
    // =========================================================================

    function stake(uint256 amount) external nonReentrant updateReward(msg.sender) {
        if (amount == 0) revert ZeroAmount();
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        _mint(msg.sender, amount);
        emit Staked(msg.sender, amount);
    }

    /// @notice Mint sRWAX on behalf of `receiver` while pulling RWAX from
    ///         msg.sender (typically a zapper that just bought RWAX).
    function stakeFor(address receiver, uint256 amount) external nonReentrant updateReward(receiver) {
        if (amount == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroAddress();
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        _mint(receiver, amount);
        emit Staked(receiver, amount);
    }

    function unstake(uint256 amount) public nonReentrant updateReward(msg.sender) {
        if (amount == 0) revert ZeroAmount();
        if (balanceOf(msg.sender) < amount) revert InsufficientBalance();
        _burn(msg.sender, amount);
        stakingToken.safeTransfer(msg.sender, amount);
        emit Unstaked(msg.sender, amount);
    }

    function claim() public nonReentrant updateReward(msg.sender) returns (uint256 reward) {
        reward = rewards[msg.sender];
        if (reward > 0) {
            rewards[msg.sender] = 0;
            rewardToken.safeTransfer(msg.sender, reward);
            emit RewardPaid(msg.sender, reward);
        }
    }

    /// @notice Convenience: unstake all + claim in one call.
    function exit() external {
        unstake(balanceOf(msg.sender));
        claim();
    }

    // =========================================================================
    //                             DISTRIBUTOR
    // =========================================================================

    /// @notice Notify a new reward amount. The caller must have already
    ///         transferred `amount` of rewardToken (USDG) to this contract.
    /// @dev    Either starts a new period or extends the existing one,
    ///         smoothing the rate.
    function notifyRewardAmount(uint256 amount) external updateReward(address(0)) {
        if (msg.sender != distributor && msg.sender != owner()) revert NotDistributor();

        if (block.timestamp >= periodFinish) {
            rewardRate = amount / rewardsDuration;
        } else {
            uint256 remaining = periodFinish - block.timestamp;
            uint256 leftover  = remaining * rewardRate;
            rewardRate = (amount + leftover) / rewardsDuration;
        }

        // Sanity: contract must hold enough rewardToken to cover the next period.
        // This prevents notifying a phantom amount.
        uint256 bal = rewardToken.balanceOf(address(this));
        if (rewardRate * rewardsDuration > bal) revert RewardTooHigh();

        lastUpdateTime = block.timestamp;
        periodFinish   = block.timestamp + rewardsDuration;
        emit RewardAdded(amount, periodFinish);
    }

    /// @notice For FeeSplitter integration: exposes the reward asset so
    ///         downstream routers can sanity-check what they're depositing.
    function rewardsToken() external view returns (address) {
        return address(rewardToken);
    }

    // =========================================================================
    //                              ADMIN
    // =========================================================================

    function setDistributor(address d) external onlyOwner {
        if (d == address(0)) revert ZeroAddress();
        emit DistributorUpdated(distributor, d);
        distributor = d;
    }

    function setRewardsDuration(uint256 d) external onlyOwner {
        // Can only change duration when no active reward stream.
        if (block.timestamp <= periodFinish) revert PeriodActive();
        if (d == 0) revert ZeroAmount();
        emit RewardsDurationUpdated(rewardsDuration, d);
        rewardsDuration = d;
    }

    /// @notice Rescue tokens accidentally sent — but never the staking or
    ///         in-period reward tokens.
    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (address(token) == address(stakingToken)) revert ZeroAmount();
        if (address(token) == address(rewardToken)) {
            // Only allow rescuing reward token *above* the committed reward stream.
            uint256 committed = block.timestamp < periodFinish
                ? (periodFinish - block.timestamp) * rewardRate
                : 0;
            uint256 bal = token.balanceOf(address(this));
            if (amount > bal - committed) revert RewardTooHigh();
        }
        token.safeTransfer(to, amount);
    }

    // ---- ERC20 hardening ---------------------------------------------------
    /// @notice sRWAX is non-transferable to keep reward accounting simple
    ///         and prevent secondary markets from gaming reward streams.
    function _update(address from, address to, uint256 value) internal override {
        // Allow mint (from=0) and burn (to=0); block transfers.
        if (from != address(0) && to != address(0)) revert("sRWAX non-transferable");
        super._update(from, to, value);
    }
}
