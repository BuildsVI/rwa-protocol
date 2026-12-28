// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable}          from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

import {IUniswapV3Router}  from "../interfaces/external/IUniswapV3Router.sol";
import {IWETH9}            from "../interfaces/external/IWETH9.sol";
import {IUSDR}             from "../interfaces/IUSDR.sol";
import {IsUSDR}            from "../interfaces/IsUSDR.sol";
import {Errors}            from "../lib/Errors.sol";

/// @title  USDRZapper
/// @notice Single-tx entry to the Senior tranche. Accepts any of USDG / USDC /
///         USDT / WETH / native ETH, converts to USDG via Uniswap V3, then
///         mints USDR and optionally wraps into sUSDR.
///
/// @dev    Design:
///          - USDG input: pass-through, no swap.
///          - Other ERC20 inputs: `exactInput` swap along a governor-configured
///            path (`inputToken -> ... -> USDG`). Slippage enforced by caller
///            (`minUsdgOut`) AND by the router's `amountOutMinimum`.
///          - Native ETH input: wrapped to WETH, then treated as WETH input.
///          - No adapter reads any oracle here; slippage is entirely the
///            caller's responsibility. The frontend must fetch quotes.
///
///         Approvals:
///          - This contract holds ZERO idle inventory between txs.
///          - Any dust left from partial fills is swept to `feeReceiver` by
///            governor via `sweep()`.
contract USDRZapper is Ownable2Step, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    error EthTransferFailed();

    IERC20  public immutable usdg;
    IUSDR   public immutable usdr;
    IsUSDR  public immutable sUSDR;
    IWETH9  public immutable weth;
    IUniswapV3Router public immutable router;

    /// @notice Uniswap V3 exactInput path from `inputToken` -> ... -> USDG.
    ///         address(0) key means "not supported" (input token not enabled).
    mapping(address => bytes) public swapPathToUsdg;

    /// @notice Uniswap V3 exactInput path USDG -> ... -> WETH, used by the ETH exits.
    bytes public swapPathUsdgToWeth;

    /// @notice Emitted when governor enables/updates a swap path.
    event PathSet(address indexed inputToken, bytes path);
    /// @notice Emitted on a successful zap.
    event Zapped(
        address indexed user,
        address indexed inputToken,
        uint256 amountIn,
        uint256 usdgOut,
        uint256 usdrOut,
        bool wrapped
    );
    /// @notice Emitted on a successful exit back to native ETH.
    event ZappedOut(address indexed user, uint256 usdrIn, uint256 usdgOut, uint256 ethOut);

    constructor(
        address usdg_,
        address usdr_,
        address sUSDR_,
        address weth_,
        address router_,
        address owner_
    ) Ownable(owner_) {
        if (usdg_ == address(0) || usdr_ == address(0) || sUSDR_ == address(0) ||
            weth_ == address(0) || router_ == address(0)) revert Errors.ZeroAddress();
        usdg   = IERC20(usdg_);
        usdr   = IUSDR(usdr_);
        sUSDR  = IsUSDR(sUSDR_);
        weth   = IWETH9(weth_);
        router = IUniswapV3Router(router_);

        // Pre-approve USDR and USDG to their respective destinations.
        IERC20(usdr_).forceApprove(sUSDR_, type(uint256).max);
        IERC20(usdg_).forceApprove(usdr_, type(uint256).max);
    }

    // ---- User entrypoints ------------------------------------------------

    /// @notice Zap any supported ERC20 into USDR (and optionally sUSDR).
    /// @param  inputToken  ERC20 the user pays with. Must have a configured path,
    ///                     or be USDG itself for pass-through.
    /// @param  amountIn    Amount of inputToken.
    /// @param  minUsdgOut  Slippage guard on the swap leg.
    /// @param  minUsdrOut  Slippage guard on the mint leg (USDR mint fee).
    /// @param  wrapToSUsdr Whether to deposit resulting USDR into sUSDR.
    function zapIn(
        address inputToken,
        uint256 amountIn,
        uint256 minUsdgOut,
        uint256 minUsdrOut,
        bool    wrapToSUsdr
    ) external nonReentrant whenNotPaused returns (uint256 usdrOut, uint256 sharesOut) {
        if (amountIn == 0) revert Errors.ZeroAmount();
        IERC20(inputToken).safeTransferFrom(msg.sender, address(this), amountIn);
        return _zapCommon(msg.sender, inputToken, amountIn, minUsdgOut, minUsdrOut, wrapToSUsdr);
    }

    /// @notice Zap native ETH into USDR (and optionally sUSDR). Wraps to WETH.
    function zapInETH(
        uint256 minUsdgOut,
        uint256 minUsdrOut,
        bool    wrapToSUsdr
    ) external payable nonReentrant whenNotPaused returns (uint256 usdrOut, uint256 sharesOut) {
        if (msg.value == 0) revert Errors.ZeroAmount();
        weth.deposit{value: msg.value}();
        return _zapCommon(msg.sender, address(weth), msg.value, minUsdgOut, minUsdrOut, wrapToSUsdr);
    }

    // ---- Core --------------------------------------------------------------

    function _zapCommon(
        address receiver,
        address inputToken,
        uint256 amountIn,
        uint256 minUsdgOut,
        uint256 minUsdrOut,
        bool    wrapToSUsdr
    ) internal returns (uint256 usdrOut, uint256 sharesOut) {
        // 1. Get USDG (pass-through if input is USDG, else swap).
        uint256 usdgAmount;
        if (inputToken == address(usdg)) {
            if (amountIn < minUsdgOut) revert Errors.SlippageExceeded(minUsdgOut, amountIn);
            usdgAmount = amountIn;
        } else {
            bytes memory path = swapPathToUsdg[inputToken];
            if (path.length == 0) revert Errors.VenueDisabled(inputToken);

            IERC20(inputToken).forceApprove(address(router), amountIn);
            IUniswapV3Router.ExactInputParams memory p = IUniswapV3Router.ExactInputParams({
                path:             path,
                recipient:        address(this),
                amountIn:         amountIn,
                amountOutMinimum: minUsdgOut
            });
            usdgAmount = router.exactInput(p);
            if (usdgAmount < minUsdgOut) revert Errors.SlippageExceeded(minUsdgOut, usdgAmount);
        }

        // 2. Mint USDR (USDG already pre-approved to USDR in constructor).
        usdrOut = usdr.mint(usdgAmount, minUsdrOut, wrapToSUsdr ? address(this) : receiver);

        // 3. Optionally wrap into sUSDR (deposit sends shares to receiver).
        if (wrapToSUsdr) {
            sharesOut = sUSDR.deposit(usdrOut, receiver);
        }

        emit Zapped(receiver, inputToken, amountIn, usdgAmount, usdrOut, wrapToSUsdr);
    }

    // ---- Exits -------------------------------------------------------------

    /// @notice Redeem USDR and leave with native ETH, in one transaction.
    ///
    /// @dev    The mirror image of `zapInETH`. Without it a user who entered
    ///         with ETH would have to redeem to USDG and then go find somewhere
    ///         to sell USDG — on a chain where almost nothing quotes USDG. An
    ///         entry path is only as good as its exit.
    ///
    ///         Requires `swapPathUsdgToWeth` to be configured.
    function zapOutToETH(
        uint256 usdrIn,
        uint256 minUsdgOut,
        uint256 minEthOut,
        address payable receiver
    ) external nonReentrant returns (uint256 ethOut) {
        if (usdrIn == 0) revert Errors.ZeroAmount();
        if (receiver == address(0)) revert Errors.ZeroAddress();

        IERC20(address(usdr)).safeTransferFrom(msg.sender, address(this), usdrIn);
        return _redeemToEth(usdrIn, minUsdgOut, minEthOut, receiver);
    }

    /// @notice Redeem sUSDR shares straight out to native ETH.
    /// @dev    Only works while `sUSDR.strictMode` is off. Under strict mode the
    ///         vault requires `cooldown()` then `claim()`, and a zapper cannot
    ///         shortcut a queue that exists on purpose — the frontend must send
    ///         the user through the cooldown flow instead.
    function zapOutSharesToETH(
        uint256 shares,
        uint256 minUsdgOut,
        uint256 minEthOut,
        address payable receiver
    ) external nonReentrant returns (uint256 ethOut) {
        if (shares == 0) revert Errors.ZeroAmount();
        if (receiver == address(0)) revert Errors.ZeroAddress();

        // Burns the caller's shares (needs share approval) and pays USDR here.
        uint256 usdrOut = sUSDR.redeem(shares, address(this), msg.sender);
        return _redeemToEth(usdrOut, minUsdgOut, minEthOut, receiver);
    }

    function _redeemToEth(
        uint256 usdrIn,
        uint256 minUsdgOut,
        uint256 minEthOut,
        address payable receiver
    ) internal returns (uint256 ethOut) {
        // 1. USDR -> USDG at the protocol's own redemption rate.
        uint256 usdgOut = usdr.redeem(usdrIn, minUsdgOut, address(this));

        // 2. USDG -> WETH along the configured route.
        bytes memory path = swapPathUsdgToWeth;
        if (path.length == 0) revert Errors.VenueDisabled(address(usdg));

        IERC20(address(usdg)).forceApprove(address(router), usdgOut);
        ethOut = router.exactInput(IUniswapV3Router.ExactInputParams({
            path:             path,
            recipient:        address(this),
            amountIn:         usdgOut,
            amountOutMinimum: minEthOut
        }));
        if (ethOut < minEthOut) revert Errors.SlippageExceeded(minEthOut, ethOut);

        // 3. Unwrap and pay out in the asset the user actually holds.
        weth.withdraw(ethOut);
        (bool ok, ) = receiver.call{value: ethOut}("");
        if (!ok) revert EthTransferFailed();

        emit ZappedOut(receiver, usdrIn, usdgOut, ethOut);
    }

    // ---- Admin -----------------------------------------------------------

    /// @notice Stop new deposits. The senior tranche's front door had no way to
    ///         close, which meant an incident could only be contained by
    ///         revoking this contract's USDR whitelist — a governor action with
    ///         wider blast radius than the situation usually calls for.
    ///
    /// @dev    Pausing gates `zapIn` and `zapInETH` only. `zapOutToETH` and
    ///         `zapOutSharesToETH` stay open by design: an emergency stops
    ///         money coming in, it never locks money in.
    function pause()   external onlyOwner { _pause();   }
    function unpause() external onlyOwner { _unpause(); }

    /// @notice Route USDG back out to WETH for the ETH exits.
    ///         Path packs `USDG | fee | WETH` (or a longer route).
    function setUsdgToWethPath(bytes calldata path) external onlyOwner {
        swapPathUsdgToWeth = path;
        emit PathSet(address(weth), path);
    }

    /// @notice Register or update the Uniswap V3 exactInput path for a token.
    ///         Path format: token0 | fee0 | token1 | fee1 | ... | USDG.
    ///         Empty `path` disables the token (any prior mapping cleared).
    function setPath(address inputToken, bytes calldata path) external onlyOwner {
        if (inputToken == address(0)) revert Errors.ZeroAddress();
        if (inputToken == address(usdg)) revert Errors.InvalidConfig(); // USDG is pass-through
        swapPathToUsdg[inputToken] = path;
        emit PathSet(inputToken, path);
    }

    /// @notice Sweep dust of a token (e.g. left after partial fills) to owner.
    function sweep(address token, address to) external onlyOwner {
        if (to == address(0)) revert Errors.ZeroAddress();
        uint256 bal = IERC20(token).balanceOf(address(this));
        if (bal > 0) IERC20(token).safeTransfer(to, bal);
    }

    /// @notice Sweep native ETH stuck in the contract (should never accrue).
    function sweepETH(address payable to) external onlyOwner {
        if (to == address(0)) revert Errors.ZeroAddress();
        (bool ok, ) = to.call{value: address(this).balance}("");
        if (!ok) revert EthTransferFailed();
    }

    // Accept ETH only via zapInETH (this receiver is for router refunds if any).
    receive() external payable {}
}
