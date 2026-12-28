// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @notice Minimal Synthetix-style StakingRewards interface used by RWAXStaking.
interface IRewardsDistributor {
    function notifyRewardAmount(uint256 reward) external;
    function rewardsToken() external view returns (address);
}

/// @title  FeeSplitter (RWA edition)
/// @notice Receives USDG (the RWAX/USDG Uniswap V3 pool fee asset, after
///         LiquidityManager.collectFees() routes here) and splits it between
///         three immutable destinations:
///
///           - stakingDest:  receives `stakingBps / 10_000`. Must implement
///                           notifyRewardAmount(uint256) (Synthetix pattern).
///                           Typically RWAXStaking.
///           - opsDest:      receives `opsBps / 10_000`. Ops wallet, pure
///                           safeTransfer.
///           - reserveDest:  receives the remainder. StrategicReserve.
///
/// @dev    Immutable destinations, immutable split ratios, permissionless
///         caller. Keepers, arbs, and holders can all trigger distribute().
///
///         RWAX (secondaryAsset) fees are forwarded raw to the reserve — never
///         market-sold. Analogous to a company holding its own equity.
contract FeeSplitter is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ---- Immutables --------------------------------------------------------
    IERC20  public immutable feeAsset;        // USDG
    IERC20  public immutable secondaryAsset;  // RWAX (may be address(0))

    address public immutable stakingDest;
    address public immutable opsDest;
    address public immutable reserveDest;

    uint16  public immutable stakingBps;
    uint16  public immutable opsBps;

    uint256 public immutable minDistribute;

    // ---- Events ------------------------------------------------------------
    event Distributed(
        address indexed caller,
        uint256 totalFeeAsset,
        uint256 toStaking,
        uint256 toOps,
        uint256 toReserve
    );
    event SecondaryForwarded(address indexed caller, uint256 amount);

    // ---- Errors ------------------------------------------------------------
    error ZeroAddress();
    error InvalidBps();
    error BelowMinDistribute();
    error NothingToForward();
    error StakingAssetMismatch();

    constructor(
        IERC20  _feeAsset,
        IERC20  _secondaryAsset,
        address _stakingDest,
        address _opsDest,
        address _reserveDest,
        uint16  _stakingBps,
        uint16  _opsBps,
        uint256 _minDistribute
    ) {
        if (address(_feeAsset) == address(0)) revert ZeroAddress();
        if (_stakingDest == address(0) || _opsDest == address(0) || _reserveDest == address(0)) {
            revert ZeroAddress();
        }
        if (uint256(_stakingBps) + uint256(_opsBps) > 10_000) revert InvalidBps();

        // Fail-fast: staking contract's rewards token MUST equal our feeAsset.
        address rewardsToken = IRewardsDistributor(_stakingDest).rewardsToken();
        if (rewardsToken != address(_feeAsset)) revert StakingAssetMismatch();

        feeAsset       = _feeAsset;
        secondaryAsset = _secondaryAsset;
        stakingDest    = _stakingDest;
        opsDest        = _opsDest;
        reserveDest    = _reserveDest;
        stakingBps     = _stakingBps;
        opsBps         = _opsBps;
        minDistribute  = _minDistribute;
    }

    // ---- Distribute --------------------------------------------------------

    function distribute() external nonReentrant returns (
        uint256 toStaking,
        uint256 toOps,
        uint256 toReserve
    ) {
        uint256 bal = feeAsset.balanceOf(address(this));
        if (bal < minDistribute) revert BelowMinDistribute();

        toStaking = (bal * stakingBps) / 10_000;
        toOps     = (bal * opsBps)     / 10_000;
        toReserve = bal - toStaking - toOps;

        if (toStaking > 0) {
            feeAsset.safeTransfer(stakingDest, toStaking);
            IRewardsDistributor(stakingDest).notifyRewardAmount(toStaking);
        }
        if (toOps > 0)     feeAsset.safeTransfer(opsDest,     toOps);
        if (toReserve > 0) feeAsset.safeTransfer(reserveDest, toReserve);

        emit Distributed(msg.sender, bal, toStaking, toOps, toReserve);
    }

    function forwardSecondaryAsset() external nonReentrant returns (uint256 amount) {
        if (address(secondaryAsset) == address(0)) revert NothingToForward();
        amount = secondaryAsset.balanceOf(address(this));
        if (amount == 0) revert NothingToForward();
        secondaryAsset.safeTransfer(reserveDest, amount);
        emit SecondaryForwarded(msg.sender, amount);
    }

    // ---- Views -------------------------------------------------------------

    function previewDistribute() external view returns (
        uint256 currentBalance,
        uint256 wouldGoToStaking,
        uint256 wouldGoToOps,
        uint256 wouldGoToReserve,
        bool    callable
    ) {
        currentBalance   = feeAsset.balanceOf(address(this));
        wouldGoToStaking = (currentBalance * stakingBps) / 10_000;
        wouldGoToOps     = (currentBalance * opsBps)     / 10_000;
        wouldGoToReserve = currentBalance - wouldGoToStaking - wouldGoToOps;
        callable         = currentBalance >= minDistribute;
    }
}
