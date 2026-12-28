// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata}    from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IYieldAdapter}     from "../../interfaces/IYieldAdapter.sol";
import {IRWAX}             from "../../interfaces/IRWAX.sol";
import {IAggregatorV3}     from "../../interfaces/external/IAggregatorV3.sol";
import {IUniswapV3Router}  from "../../interfaces/external/IUniswapV3Router.sol";
import {Errors}            from "../../lib/Errors.sol";

/// @title  StockBasketAdapter
/// @notice Holds a curated basket of tokenized equities (e.g. AAPL, TSLA, NVDA,
///         SPY, QQQ, SGOV, SLV) on Robinhood Chain and reports the aggregate
///         USD value to the Treasury. Also exposes `allFeedsOpen()` so the
///         NAVOracle can freeze the protocol while the equity market is closed.
///
/// @dev    Design decisions for v1:
///           - **Manual rebalance**: Treasury sends USDG here, governor calls
///             `swapIn(token, path)` to route USDG → stock via Uniswap V3.
///             Automated target-weight rebalancing is a v2 concern.
///           - **Per-feed liveness**: each configured stock has a Chainlink
///             feed heartbeat (default 15 min during market hours). If ANY
///             feed is stale, `allFeedsOpen()` returns false → NAVOracle
///             freezes PegController + JuniorATM until reopen.
///           - **Withdrawal to USDG**: `withdraw()` routes stock → USDG via
///             Uniswap V3 exactInput path pre-configured per token. This lets
///             Treasury retire capital cleanly.
///           - **Feed staleness == market closed**: Chainlink equity feeds
///             stop updating outside 09:30–16:00 ET Mon–Fri. Using heartbeat
///             gives us a market-hours proxy without a separate NYSE oracle.
///
///         Implements the `IStockBasketAdapter` interface expected by
///         NAVOracle (see NAVOracle.sol for the locally-declared interface).
contract StockBasketAdapter is IYieldAdapter, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 internal constant WAD = 1e18;

    IRWAX            public immutable rwax;
    IERC20           public immutable usdg;
    IUniswapV3Router public immutable router;   // Uniswap V3 SwapRouter02

    string private _name;
    uint8  public immutable usdgDecimals;

    // ---- Basket configuration ---------------------------------------------
    struct StockConfig {
        bool           enabled;
        IAggregatorV3  feed;         // Chainlink AAPL/USD, TSLA/USD, ...
        uint32         heartbeat;    // seconds (market hours only)
        uint16         targetWeightBps; // informational only in v1
        bytes          usdgToStockPath; // Uniswap V3 exactInput path (USDG → stock)
        bytes          stockToUsdgPath; // Uniswap V3 exactInput path (stock → USDG)
        uint8          decimals;     // cached stock token decimals
    }

    address[] public tokens;
    mapping(address => StockConfig) public configs;
    mapping(address => bool) public isRegistered;

    // ---- Modifiers --------------------------------------------------------
    modifier onlyTreasury() {
        if (msg.sender != rwax.treasury()) revert Errors.NotAuthorized(msg.sender);
        _;
    }
    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }
    modifier onlyGovernorOrGuardian() {
        if (msg.sender != rwax.governor() && msg.sender != rwax.guardian()) {
            revert Errors.NotAuthorized(msg.sender);
        }
        _;
    }

    // ---- Events -----------------------------------------------------------
    event StockRegistered(address indexed token, address feed, uint32 heartbeat);
    event StockDisabled(address indexed token);
    event WeightUpdated(address indexed token, uint16 bps);
    event PathUpdated(address indexed token, bytes usdgToStock, bytes stockToUsdg);
    event SwapIn(address indexed token, uint256 usdgIn, uint256 stockOut);
    event SwapOut(address indexed token, uint256 stockIn, uint256 usdgOut);
    event USDGReturned(uint256 amount, address to);

    constructor(address rwax_, address usdg_, address router_, string memory name_) {
        if (rwax_ == address(0) || usdg_ == address(0) || router_ == address(0)) revert Errors.ZeroAddress();
        rwax    = IRWAX(rwax_);
        usdg    = IERC20(usdg_);
        router  = IUniswapV3Router(router_);
        _name   = name_;
        usdgDecimals = IERC20Metadata(usdg_).decimals();
    }

    // ---- IYieldAdapter ----------------------------------------------------

    function asset() external view returns (address) { return address(usdg); }
    function name()  external view returns (string memory) { return _name; }

    /// @notice USDG-native value of the basket (idle USDG + stocks priced via feeds).
    ///         For Treasury NAV accounting.
    function totalAssets() public view returns (uint256) {
        uint256 usd18 = totalValueUsd();
        // Convert 1e18-USD → USDG-native.
        if (usdgDecimals == 18) return usd18;
        if (usdgDecimals <  18) return usd18 / (10 ** (18 - usdgDecimals));
        return usd18 * (10 ** (usdgDecimals - 18));
    }

    /// @notice Deposit path: Treasury forwards USDG; this contract just holds
    ///         it until a governor-triggered `swapIn(..)` rebalances into
    ///         stock tokens. No auto-swap on deposit (avoids MEV / sandwich).
    function deposit(uint256 amount) external onlyTreasury {
        if (amount == 0) revert Errors.ZeroAmount();
        // No-op beyond the transfer that Treasury already performed.
        // The idle USDG is included in totalAssets() via balanceOf(this).
    }

    /// @notice Withdraw path: return idle USDG first; if insufficient, revert.
    ///         For deeper withdrawals the governor must first call
    ///         `swapOut(token, amount)` to convert stocks back to USDG.
    function withdraw(uint256 amount, address to) external onlyTreasury returns (uint256 withdrawn) {
        if (amount == 0) revert Errors.ZeroAmount();
        if (to == address(0)) revert Errors.ZeroAddress();
        uint256 idle = usdg.balanceOf(address(this));
        if (idle < amount) revert Errors.InsufficientLiquidity();
        usdg.safeTransfer(to, amount);
        emit USDGReturned(amount, to);
        return amount;
    }

    function maxWithdraw() external view returns (uint256) {
        return usdg.balanceOf(address(this));
    }

    // ---- IStockBasketAdapter (called by NAVOracle) -------------------------

    /// @notice Aggregate USD (1e18) value of everything held by this adapter:
    ///         idle USDG (assumed ≈ $1) + each stock priced via its feed.
    function totalValueUsd() public view returns (uint256 valueUsd) {
        // Idle USDG → USD 1e18 (USDG is a $1 stable; sanity-checked upstream by NAVOracle).
        uint256 idle = usdg.balanceOf(address(this));
        valueUsd = _toUsd18(idle, usdgDecimals);

        uint256 n = tokens.length;
        for (uint256 i = 0; i < n; ++i) {
            address token = tokens[i];
            StockConfig storage c = configs[token];
            if (!c.enabled) continue;
            uint256 bal = IERC20(token).balanceOf(address(this));
            if (bal == 0) continue;
            uint256 px = _readFeedUsd(c.feed);          // 1e18 USD per stock
            uint256 balUsd = (_toUsd18(bal, c.decimals) * px) / WAD;
            valueUsd += balUsd;
        }
    }

    /// @notice True iff every enabled feed has updated within its heartbeat.
    ///         When the equity market is closed, feeds stop → returns false.
    function allFeedsOpen() external view returns (bool) {
        uint256 n = tokens.length;
        if (n == 0) return true; // vacuous truth: no equities → nothing to freeze on
        for (uint256 i = 0; i < n; ++i) {
            StockConfig storage c = configs[tokens[i]];
            if (!c.enabled) continue;
            (, int256 ans,, uint256 updatedAt,) = c.feed.latestRoundData();
            if (ans <= 0) return false;
            if (block.timestamp - updatedAt > c.heartbeat) return false;
        }
        return true;
    }

    // ---- Rebalancing (governor) -------------------------------------------

    /// @notice Swap up to `usdgIn` of idle USDG into `token` via Uniswap V3.
    function swapIn(address token, uint256 usdgIn, uint256 minStockOut) external onlyGovernor nonReentrant returns (uint256 stockOut) {
        StockConfig storage c = configs[token];
        if (!c.enabled) revert Errors.VenueDisabled(token);
        if (usdgIn == 0) revert Errors.ZeroAmount();

        usdg.forceApprove(address(router), usdgIn);
        IUniswapV3Router.ExactInputParams memory p = IUniswapV3Router.ExactInputParams({
            path:             c.usdgToStockPath,
            recipient:        address(this),
            amountIn:         usdgIn,
            amountOutMinimum: minStockOut
        });
        stockOut = router.exactInput(p);
        emit SwapIn(token, usdgIn, stockOut);
    }

    /// @notice Swap `stockIn` of a stock token back to USDG via Uniswap V3.
    function swapOut(address token, uint256 stockIn, uint256 minUsdgOut) external onlyGovernor nonReentrant returns (uint256 usdgOut) {
        StockConfig storage c = configs[token];
        if (!c.enabled) revert Errors.VenueDisabled(token);
        if (stockIn == 0) revert Errors.ZeroAmount();

        IERC20(token).forceApprove(address(router), stockIn);
        IUniswapV3Router.ExactInputParams memory p = IUniswapV3Router.ExactInputParams({
            path:             c.stockToUsdgPath,
            recipient:        address(this),
            amountIn:         stockIn,
            amountOutMinimum: minUsdgOut
        });
        usdgOut = router.exactInput(p);
        emit SwapOut(token, stockIn, usdgOut);
    }

    // ---- Admin ------------------------------------------------------------

    function registerStock(
        address token,
        address feed,
        uint32  heartbeat,
        uint16  targetWeightBps,
        bytes calldata usdgToStock,
        bytes calldata stockToUsdg
    ) external onlyGovernor {
        if (token == address(0) || feed == address(0)) revert Errors.ZeroAddress();
        // Heartbeat doubles as the market-hours proxy: a short value (30-60 min)
        // makes `allFeedsOpen()` go false overnight and at weekends, freezing
        // the ATM and peg engine while equities are untradeable. The ceiling is
        // 48h — one full Chainlink heartbeat plus slack — so governance can
        // also opt a 24/7 asset (or a feed with a long deviation-driven cadence)
        // out of the freeze entirely. Robinhood Chain equity feeds publish with
        // an 86400s heartbeat and deviation-triggered updates during RTH.
        if (heartbeat == 0 || heartbeat > 48 hours)    revert Errors.InvalidConfig();
        if (targetWeightBps > 10_000)                  revert Errors.InvalidConfig();

        if (!isRegistered[token]) {
            tokens.push(token);
            isRegistered[token] = true;
        }
        configs[token] = StockConfig({
            enabled:          true,
            feed:             IAggregatorV3(feed),
            heartbeat:        heartbeat,
            targetWeightBps:  targetWeightBps,
            usdgToStockPath:  usdgToStock,
            stockToUsdgPath:  stockToUsdg,
            decimals:         IERC20Metadata(token).decimals()
        });
        emit StockRegistered(token, feed, heartbeat);
    }

    function disableStock(address token) external onlyGovernorOrGuardian {
        StockConfig storage c = configs[token];
        c.enabled = false;
        emit StockDisabled(token);
    }

    function setTargetWeight(address token, uint16 bps) external onlyGovernor {
        if (bps > 10_000) revert Errors.InvalidConfig();
        configs[token].targetWeightBps = bps;
        emit WeightUpdated(token, bps);
    }

    function setPaths(address token, bytes calldata usdgToStock, bytes calldata stockToUsdg) external onlyGovernor {
        configs[token].usdgToStockPath = usdgToStock;
        configs[token].stockToUsdgPath = stockToUsdg;
        emit PathUpdated(token, usdgToStock, stockToUsdg);
    }

    function stockCount() external view returns (uint256) { return tokens.length; }

    // ---- Internals --------------------------------------------------------

    /// @dev Normalize an amount from `d` decimals to 1e18 USD.
    function _toUsd18(uint256 amount, uint8 d) internal pure returns (uint256) {
        if (d == 18) return amount;
        if (d <  18) return amount * (10 ** (18 - d));
        return amount / (10 ** (d - 18));
    }

    /// @dev Read Chainlink feed and normalize to 1e18 USD.
    function _readFeedUsd(IAggregatorV3 feed) internal view returns (uint256) {
        (, int256 ans,, uint256 updatedAt,) = feed.latestRoundData();
        if (ans <= 0) revert Errors.PriceOutOfBand(ans);
        // Not asserting heartbeat here on purpose — market-hours awareness is
        // done in `allFeedsOpen()`. This lets read-only NAV keep working with
        // last-known price after close (informational). NAVOracle enforces
        // freshness via the market-open circuit breaker.
        updatedAt; // silence unused warning
        uint8 d = feed.decimals();
        if (d == 18) return uint256(ans);
        if (d <  18) return uint256(ans) * (10 ** (18 - d));
        return uint256(ans) / (10 ** (d - 18));
    }
}
