// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}             from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}          from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}    from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRWAX}              from "../interfaces/IRWAX.sol";
import {IJuniorATM}         from "../interfaces/IJuniorATM.sol";
import {INAVOracle}         from "../interfaces/INAVOracle.sol";
import {ITreasury}          from "../interfaces/ITreasury.sol";
import {IYieldDistributor}  from "../interfaces/IYieldDistributor.sol";
import {IUniswapV3Router}   from "../interfaces/external/IUniswapV3Router.sol";
import {Errors}             from "../lib/Errors.sol";

/// @title  JuniorATM (mNAV Engine, RWA edition)
/// @notice Mints fresh RWAX and sells it for USDG whenever RWAX trades at a
///         meaningful premium to its NAV. Proceeds are split:
///           subsidyShare → YieldDistributor (subsidises USDR dividend).
///           rest         → Treasury (accretive, lifts NAV-per-RWAX).
///
/// @dev    Anti-abuse guardrails:
///         - Premium threshold (default 500 bps).
///         - Per-epoch RWAX issuance cap.
///         - Slippage guard (router enforces `amountOutMinimum`; double-checked).
///         - NAVOracle.assertHealthy() — reverts if equity market is closed
///           OR USDG has depegged OR RV below band.
///         - Permissionless trigger, rate-limited per epoch.
///         - All proceeds in USDG only.
contract JuniorATM is IJuniorATM, ReentrancyGuard {
    using SafeERC20 for IERC20;

    IRWAX  public immutable rwax;
    IERC20 public immutable usdg;

    uint16  public override premiumThresholdBps = 500;   // 5% above NAV
    uint16  public override subsidyShareBps     = 5_000; // 50/50 default
    uint256 public override epochIssueCap;               // absolute RWAX per epoch
    uint64  public epochLength;                          // seconds

    /// @notice Uniswap V3 fee tier for a DIRECT RWAX/USDG pool (500 = 0.05%,
    ///         3000 = 0.3%, 10000 = 1%). Unused at launch: RWAX pairs against
    ///         WETH, so `swapPath` is set and the multi-hop branch is taken.
    ///         Kept for the case where a direct USDG pool is ever created.
    uint24  public poolFee = 3000;

    address public override swapRouter;

    /// @notice Optional multi-hop Uniswap V3 path packing (tokenIn, fee, mid, fee, tokenOut).
    ///         When length > 0 the ATM routes RWAX → USDG through this path
    ///         via `exactInput`. When empty, the legacy single-hop `exactInputSingle`
    ///         is used with `poolFee`. This lets governance route through
    ///         RWAX/WETH ↔ WETH/USDG when there is no direct RWAX/USDG pool at
    ///         launch, without redeploying the ATM.
    bytes public swapPath;

    // Per-epoch tracking.
    mapping(uint64 => uint256) public mintedInEpoch;

    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(
        address rwax_,
        address usdg_,
        address router_,
        uint64  epochLength_,
        uint256 epochIssueCap_
    ) {
        if (rwax_ == address(0) || usdg_ == address(0) || router_ == address(0)) revert Errors.ZeroAddress();
        if (epochLength_ == 0) revert Errors.InvalidConfig();
        rwax           = IRWAX(rwax_);
        usdg           = IERC20(usdg_);
        swapRouter     = router_;
        epochLength    = epochLength_;
        epochIssueCap  = epochIssueCap_;
    }

    /// @inheritdoc IJuniorATM
    function execute(uint256 rwaxOutMax, uint256 minUsdgOut) external nonReentrant returns (uint256 usdgProceeds) {
        if (rwaxOutMax == 0) revert Errors.ZeroAmount();

        INAVOracle oracle = INAVOracle(rwax.navOracle());
        oracle.assertHealthy(); // freezes ATM while equity market is closed

        // Premium check.
        int256 premium = oracle.rwaxPremiumBps();
        if (premium < int256(uint256(premiumThresholdBps))) {
            revert Errors.PremiumTooLow(premium);
        }

        // Epoch cap check.
        uint64 epoch = uint64(block.timestamp) / epochLength;
        uint256 used = mintedInEpoch[epoch];
        if (used >= epochIssueCap) revert Errors.RateLimitHit();
        uint256 remaining = epochIssueCap - used;
        uint256 toMint = rwaxOutMax > remaining ? remaining : rwaxOutMax;

        // Mint fresh RWAX to self (registry gate enforces this contract == juniorATM).
        rwax.mintFromATM(address(this), toMint);
        mintedInEpoch[epoch] = used + toMint;

        // Approve router and sell RWAX → USDG on Uniswap V3.
        // If governance has configured a multi-hop swapPath (e.g. RWAX→WETH→USDG),
        // route through it; otherwise fall back to single-hop RWAX→USDG at `poolFee`.
        IERC20(address(rwax)).forceApprove(swapRouter, toMint);
        if (swapPath.length > 0) {
            IUniswapV3Router.ExactInputParams memory mparams = IUniswapV3Router.ExactInputParams({
                path:             swapPath,
                recipient:        address(this),
                amountIn:         toMint,
                amountOutMinimum: minUsdgOut
            });
            usdgProceeds = IUniswapV3Router(swapRouter).exactInput(mparams);
        } else {
            IUniswapV3Router.ExactInputSingleParams memory params = IUniswapV3Router.ExactInputSingleParams({
                tokenIn:           address(rwax),
                tokenOut:          address(usdg),
                fee:               poolFee,
                recipient:         address(this),
                amountIn:          toMint,
                amountOutMinimum:  minUsdgOut,
                sqrtPriceLimitX96: 0
            });
            usdgProceeds = IUniswapV3Router(swapRouter).exactInputSingle(params);
        }
        if (usdgProceeds < minUsdgOut) revert Errors.SlippageExceeded(minUsdgOut, usdgProceeds);

        // Split proceeds.
        uint256 toSubsidy  = (usdgProceeds * subsidyShareBps) / 10_000;
        uint256 toTreasury = usdgProceeds - toSubsidy;

        ITreasury treasury = ITreasury(rwax.treasury());
        usdg.safeTransfer(address(treasury), toTreasury);

        if (toSubsidy > 0) {
            address dist = rwax.yieldDistributor();
            usdg.safeTransfer(dist, toSubsidy);
            IYieldDistributor(dist).push(toSubsidy);
        }

        emit ATMExecuted(epoch, toMint, usdgProceeds, toTreasury, toSubsidy);
    }

    // ---- Admin -------------------------------------------------------------

    function setPremiumThresholdBps(uint16 bps) external onlyGovernor {
        if (bps > 10_000) revert Errors.InvalidConfig();
        emit ParamUpdated("PREMIUM_THRESHOLD", premiumThresholdBps, bps);
        premiumThresholdBps = bps;
    }

    function setSubsidyShareBps(uint16 bps) external onlyGovernor {
        if (bps > 10_000) revert Errors.InvalidConfig();
        emit ParamUpdated("SUBSIDY_SHARE", subsidyShareBps, bps);
        subsidyShareBps = bps;
    }

    function setEpochIssueCap(uint256 cap) external onlyGovernor {
        emit ParamUpdated("EPOCH_ISSUE_CAP", epochIssueCap, cap);
        epochIssueCap = cap;
    }

    function setSwapRouter(address r) external onlyGovernor {
        if (r == address(0)) revert Errors.ZeroAddress();
        emit ParamUpdated("SWAP_ROUTER", uint256(uint160(swapRouter)), uint256(uint160(r)));
        swapRouter = r;
    }

    function setPoolFee(uint24 fee) external onlyGovernor {
        if (fee != 100 && fee != 500 && fee != 3000 && fee != 10000) revert Errors.InvalidConfig();
        emit ParamUpdated("POOL_FEE", uint256(poolFee), uint256(fee));
        poolFee = fee;
    }

    /// @notice Set (or clear) the Uniswap V3 multi-hop swap path used by
    ///         `execute()`. Passing an empty byte string clears it and reverts
    ///         to single-hop `exactInputSingle` with `poolFee`.
    /// @dev    A valid V3 path packs endpoints as 20 bytes address + 3 bytes
    ///         fee + 20 bytes address + ... . For non-empty paths we require:
    ///           - length ≥ 43 (single hop = 20+3+20)
    ///           - length matches multi-hop pattern (20 + N*(3+20))
    ///           - first 20 bytes == RWAX
    ///           - last 20 bytes  == USDG
    ///         Anything else is rejected up front so the router can never
    ///         drain the ATM's freshly-minted RWAX into an unexpected token.
    event SwapPathSet(bytes path);

    function setSwapPath(bytes calldata path) external onlyGovernor {
        if (path.length == 0) {
            swapPath = "";
            emit SwapPathSet("");
            return;
        }
        // Minimum single hop.
        if (path.length < 43) revert Errors.InvalidConfig();
        // (length - 20) must be a multiple of 23 (fee + tokenOut).
        if ((path.length - 20) % 23 != 0) revert Errors.InvalidConfig();

        address first;
        address last;
        uint256 lastOffset = path.length - 20; // start of the final address
        // solhint-disable-next-line no-inline-assembly
        assembly {
            first := shr(96, calldataload(path.offset))
            last  := shr(96, calldataload(add(path.offset, lastOffset)))
        }
        if (first != address(rwax) || last != address(usdg)) revert Errors.InvalidConfig();

        swapPath = path;
        emit SwapPathSet(path);
    }
}
