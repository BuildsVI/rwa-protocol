// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}          from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}       from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable}        from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable}         from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step}    from "@openzeppelin/contracts/access/Ownable2Step.sol";

import {IUniswapV3Router} from "../interfaces/external/IUniswapV3Router.sol";
import {IWETH9}           from "../interfaces/external/IWETH9.sol";
import {Errors}           from "../lib/Errors.sol";

interface IRWAXStakingMin {
    function stakeFor(address receiver, uint256 amount) external;
}

/// @title  RWAXZapper (RWA edition)
/// @notice The junior tranche's retail door, denominated in **native ETH**.
///
///           buyWithETH   — ETH → WETH → RWAX, optionally staked, in one tx.
///           sellForETH   — RWAX → WETH → ETH, in one tx.
///           buyWithToken — same, for anyone who already holds USDG or another
///                          routed ERC-20.
///
/// @dev    WHY ETH IS THE DEFAULT
///         RWAX's pool is RWAX/WETH, because WETH is what Robinhood Chain
///         actually trades against — it is the counterparty on roughly half of
///         the chain's Uniswap V2 pairs while USDG is on well under 1%. A user
///         arriving from a bot, an aggregator or a chart holds ETH, so ETH is
///         the path that must be one hop and one transaction. USDG is supported
///         as a routed alternative, not as the price of admission.
///
///         Because the pool is RWAX/WETH, the ETH legs are a *single* hop:
///         wrap, `exactInputSingle`, done. Non-ETH inputs use a governor-set
///         `exactInput` path so a new venue never requires a redeploy.
///
///         Slippage is entirely the caller's responsibility — nothing here
///         reads an oracle. The frontend must quote and pass `minOut`; the
///         router enforces it and we re-check the result.
///
///         The contract holds no inventory between transactions.
contract RWAXZapper is Ownable2Step, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    IERC20           public immutable usdg;
    IERC20           public immutable rwax;
    IWETH9           public immutable weth;
    IUniswapV3Router public immutable swapRouter;
    IRWAXStakingMin  public immutable staking;

    /// @notice Uniswap V3 fee tier of the RWAX/WETH pool. Settable because the
    ///         launch tier is a judgement call that may want revisiting without
    ///         redeploying every integration.
    uint24 public poolFee;

    /// @notice `exactInput` path `token -> ... -> RWAX` for non-ETH inputs.
    mapping(address => bytes) public pathToRwax;

    event Bought(address indexed user, address indexed tokenIn, uint256 amountIn, uint256 rwaxOut, bool staked);
    event Sold(address indexed user, uint256 rwaxIn, uint256 ethOut);
    event PoolFeeSet(uint24 fee);
    event PathToRwaxSet(address indexed tokenIn, bytes path);

    error ZeroAmount();
    error SlippageRwax(uint256 got, uint256 min);
    error SlippageEth(uint256 got, uint256 min);
    error EthTransferFailed();

    constructor(
        IERC20 _usdg,
        IERC20 _rwax,
        IWETH9 _weth,
        IUniswapV3Router _router,
        IRWAXStakingMin _staking,
        uint24 _poolFee,
        address _owner
    ) Ownable(_owner) {
        if (address(_usdg) == address(0) || address(_rwax) == address(0) || address(_weth) == address(0)
            || address(_router) == address(0) || address(_staking) == address(0)) revert Errors.ZeroAddress();

        usdg       = _usdg;
        rwax       = _rwax;
        weth       = _weth;
        swapRouter = _router;
        staking    = _staking;
        poolFee    = _poolFee;

        IERC20(address(_weth)).forceApprove(address(_router),  type(uint256).max);
        IERC20(address(_rwax)).forceApprove(address(_router),  type(uint256).max);
        IERC20(address(_rwax)).forceApprove(address(_staking), type(uint256).max);
    }

    // ---- Buy ---------------------------------------------------------------

    /// @notice Buy RWAX with the chain's native ETH, optionally staking it.
    /// @param  minRwaxOut Slippage guard. Quote this off-chain; do not pass 0.
    /// @param  stake      Stake the RWAX to `receiver` instead of transferring it.
    /// @param  receiver   Who ends up with the RWAX (or the stake).
    function buyWithETH(uint256 minRwaxOut, bool stake, address receiver)
        external
        payable
        nonReentrant
        whenNotPaused
        returns (uint256 rwaxOut)
    {
        if (msg.value == 0) revert ZeroAmount();
        if (receiver == address(0)) revert Errors.ZeroAddress();

        weth.deposit{value: msg.value}();
        rwaxOut = _swapWethToRwax(msg.value, minRwaxOut);
        _deliver(rwaxOut, stake, receiver);

        emit Bought(receiver, address(0), msg.value, rwaxOut, stake);
    }

    /// @notice Buy RWAX with an ERC-20 that has a configured route (e.g. USDG).
    function buyWithToken(
        address tokenIn,
        uint256 amountIn,
        uint256 minRwaxOut,
        bool    stake,
        address receiver
    ) external nonReentrant whenNotPaused returns (uint256 rwaxOut) {
        if (amountIn == 0) revert ZeroAmount();
        if (receiver == address(0)) revert Errors.ZeroAddress();

        bytes memory path = pathToRwax[tokenIn];
        if (path.length == 0) revert Errors.VenueDisabled(tokenIn);

        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);
        IERC20(tokenIn).forceApprove(address(swapRouter), amountIn);

        rwaxOut = swapRouter.exactInput(IUniswapV3Router.ExactInputParams({
            path:             path,
            recipient:        address(this),
            amountIn:         amountIn,
            amountOutMinimum: minRwaxOut
        }));
        if (rwaxOut < minRwaxOut) revert SlippageRwax(rwaxOut, minRwaxOut);

        _deliver(rwaxOut, stake, receiver);
        emit Bought(receiver, tokenIn, amountIn, rwaxOut, stake);
    }

    // ---- Sell --------------------------------------------------------------

    /// @notice Sell RWAX and receive native ETH. The exit that mirrors
    ///         `buyWithETH`, so a holder never has to learn what WETH is.
    /// @dev    Deliberately NOT `whenNotPaused`. Pausing is an emergency lever
    ///         for stopping money coming IN; a holder must always be able to
    ///         get out. A pause that blocks exits does not contain an incident,
    ///         it traps everyone inside one.
    function sellForETH(uint256 rwaxIn, uint256 minEthOut, address payable receiver)
        external
        nonReentrant
        returns (uint256 ethOut)
    {
        if (rwaxIn == 0) revert ZeroAmount();
        if (receiver == address(0)) revert Errors.ZeroAddress();

        rwax.safeTransferFrom(msg.sender, address(this), rwaxIn);

        ethOut = swapRouter.exactInputSingle(IUniswapV3Router.ExactInputSingleParams({
            tokenIn:           address(rwax),
            tokenOut:          address(weth),
            fee:               poolFee,
            recipient:         address(this),
            amountIn:          rwaxIn,
            amountOutMinimum:  minEthOut,
            sqrtPriceLimitX96: 0
        }));
        if (ethOut < minEthOut) revert SlippageEth(ethOut, minEthOut);

        weth.withdraw(ethOut);
        (bool ok, ) = receiver.call{value: ethOut}("");
        if (!ok) revert EthTransferFailed();

        emit Sold(receiver, rwaxIn, ethOut);
    }

    // ---- Internals ---------------------------------------------------------

    function _swapWethToRwax(uint256 amountIn, uint256 minRwaxOut) internal returns (uint256 rwaxOut) {
        rwaxOut = swapRouter.exactInputSingle(IUniswapV3Router.ExactInputSingleParams({
            tokenIn:           address(weth),
            tokenOut:          address(rwax),
            fee:               poolFee,
            recipient:         address(this),
            amountIn:          amountIn,
            amountOutMinimum:  minRwaxOut,
            sqrtPriceLimitX96: 0
        }));
        if (rwaxOut < minRwaxOut) revert SlippageRwax(rwaxOut, minRwaxOut);
    }

    function _deliver(uint256 rwaxOut, bool stake, address receiver) internal {
        if (stake) staking.stakeFor(receiver, rwaxOut);
        else       rwax.safeTransfer(receiver, rwaxOut);
    }

    // ---- Admin -------------------------------------------------------------

    function pause()   external onlyOwner { _pause();   }
    function unpause() external onlyOwner { _unpause(); }

    function setPoolFee(uint24 fee) external onlyOwner {
        if (fee != 100 && fee != 500 && fee != 3000 && fee != 10000) revert Errors.InvalidConfig();
        poolFee = fee;
        emit PoolFeeSet(fee);
    }

    /// @notice Route an ERC-20 into RWAX. Path packs `tokenIn | fee | ... | RWAX`.
    ///         Empty path disables the token.
    function setPathToRwax(address tokenIn, bytes calldata path) external onlyOwner {
        if (tokenIn == address(0)) revert Errors.ZeroAddress();
        pathToRwax[tokenIn] = path;
        emit PathToRwaxSet(tokenIn, path);
    }

    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert Errors.ZeroAddress();
        token.safeTransfer(to, amount);
    }

    function rescueETH(address payable to) external onlyOwner {
        if (to == address(0)) revert Errors.ZeroAddress();
        (bool ok, ) = to.call{value: address(this).balance}("");
        if (!ok) revert EthTransferFailed();
    }

    /// @dev Only ever receives ETH from `weth.withdraw()` during `sellForETH`.
    receive() external payable {}
}
