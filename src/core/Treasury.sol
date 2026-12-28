// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata}    from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRWAX}             from "../interfaces/IRWAX.sol";
import {ITreasury}         from "../interfaces/ITreasury.sol";
import {IYieldAdapter}     from "../interfaces/IYieldAdapter.sol";
import {IUSDR}             from "../interfaces/IUSDR.sol";
import {Errors}            from "../lib/Errors.sol";

/// @title  Treasury
/// @notice USDG-denominated treasury. Holds idle USDG and routes to yield
///         adapters (Morpho USDG vault v1; StockBasketAdapter optional).
///         Owns all NAV / redemption-value accounting.
/// @dev    Accounting is USDG-native. Adapters report totalAssets() in
///         USDG-equivalent units (StockBasketAdapter converts via NAVOracle).
///
///         Redemption value in USD (1e18):
///           if TCV_usdg (normalized to 1e18) >= USDR.totalSupply()  →  1e18 (par)
///           else                                                  →  TCV/supply pro-rata
contract Treasury is ITreasury, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 internal constant WAD = 1e18;

    // ---- Immutables --------------------------------------------------------
    IRWAX   public immutable rwax;
    IERC20  public immutable usdg;
    uint8   private immutable _usdgDecimals;
    uint256 private immutable _usdgUnit;

    // ---- Adapters ----------------------------------------------------------
    address[] public adapters;
    mapping(address => uint256) public weightBps;
    mapping(address => bool)    public isAdapter;

    // ---- Parameters --------------------------------------------------------
    uint16 public performanceFeeBps = 1_000; // 10% of yield to junior
    uint16 public constant MAX_PERF_FEE_BPS = 3_000;
    uint256 public hwm; // high-water mark, in USDG native units

    address public perfFeeReceiver;

    // ---- Modifiers ---------------------------------------------------------
    modifier onlyGovernor() {
        if (msg.sender != rwax.governor()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    modifier onlySeniorOrDistributor() {
        if (
            msg.sender != rwax.usdr() &&
            msg.sender != rwax.yieldDistributor() &&
            msg.sender != rwax.juniorATM()
        ) {
            revert Errors.NotAuthorized(msg.sender);
        }
        _;
    }

    constructor(address rwax_, address usdg_, address perfFeeReceiver_) {
        if (rwax_ == address(0) || usdg_ == address(0) || perfFeeReceiver_ == address(0)) revert Errors.ZeroAddress();
        rwax = IRWAX(rwax_);
        usdg = IERC20(usdg_);
        _usdgDecimals = IERC20Metadata(usdg_).decimals();
        _usdgUnit = 10 ** _usdgDecimals;
        perfFeeReceiver = perfFeeReceiver_;
    }

    // ---- NAV accounting ----------------------------------------------------

    /// @inheritdoc ITreasury
    /// @dev Returns USDG-native units (usually 6 or 18 decimals).
    function totalCollateralValue() public view returns (uint256 total) {
        total = usdg.balanceOf(address(this));
        uint256 n = adapters.length;
        for (uint256 i; i < n; ++i) {
            total += IYieldAdapter(adapters[i]).totalAssets();
        }
    }

    /// @inheritdoc ITreasury
    /// @dev Senior liabilities in USDG-native units.
    ///      USDR is 18-dec, so scale: liab_usdg = supply * _usdgUnit / 1e18.
    function totalSeniorLiabilities() public view returns (uint256) {
        uint256 usdrSupply = IUSDR(rwax.usdr()).totalSupply(); // 1e18-scaled
        return (usdrSupply * _usdgUnit) / WAD;
    }

    /// @inheritdoc ITreasury
    function juniorNAV() external view returns (uint256) {
        uint256 tcv  = totalCollateralValue();
        uint256 liab = totalSeniorLiabilities();
        return tcv > liab ? tcv - liab : 0;
    }

    /// @inheritdoc ITreasury
    function redemptionValue() public view returns (uint256) {
        uint256 usdrSupply = IUSDR(rwax.usdr()).totalSupply();
        if (usdrSupply == 0) return WAD;

        // Both `tcvUsd18` and `usdrSupply` are in 1e18 USD units.
        uint256 tcvUsd18 = (totalCollateralValue() * WAD) / _usdgUnit;
        if (tcvUsd18 >= usdrSupply) return WAD;
        return (tcvUsd18 * WAD) / usdrSupply;
    }

    // ---- Liquidity pulls (privileged) --------------------------------------

    /// @inheritdoc ITreasury
    function pull(address to, uint256 amount) external nonReentrant onlySeniorOrDistributor {
        if (amount == 0) revert Errors.ZeroAmount();
        _ensureIdle(amount);
        usdg.safeTransfer(to, amount);
        emit Pulled(to, amount);
    }

    function pushUSDG(uint256 amount) external {
        if (amount == 0) revert Errors.ZeroAmount();
        usdg.safeTransferFrom(msg.sender, address(this), amount);
        emit Pushed(msg.sender, amount);
    }

    // ---- Adapters ----------------------------------------------------------

    function addAdapter(address adapter, uint256 _weightBps) external onlyGovernor {
        if (adapter == address(0)) revert Errors.ZeroAddress();
        if (isAdapter[adapter]) revert Errors.InvalidConfig();
        if (_weightBps > 10_000) revert Errors.InvalidConfig();
        // We tolerate adapters whose asset() may not be exactly USDG (e.g. a
        // StockBasketAdapter). They MUST report totalAssets() in USDG-equivalent.
        adapters.push(adapter);
        isAdapter[adapter] = true;
        weightBps[adapter] = _weightBps;
        emit AdapterAdded(adapter, _weightBps);
    }

    function removeAdapter(address adapter) external onlyGovernor {
        if (!isAdapter[adapter]) revert Errors.InvalidConfig();
        uint256 bal = IYieldAdapter(adapter).totalAssets();
        if (bal > 0) {
            IYieldAdapter(adapter).withdraw(bal, address(this));
        }
        uint256 n = adapters.length;
        for (uint256 i; i < n; ++i) {
            if (adapters[i] == adapter) {
                adapters[i] = adapters[n - 1];
                adapters.pop();
                break;
            }
        }
        isAdapter[adapter] = false;
        delete weightBps[adapter];
        emit AdapterRemoved(adapter);
    }

    function rebalance(address adapter, uint256 targetAssets) external onlyGovernor nonReentrant {
        if (!isAdapter[adapter]) revert Errors.VenueDisabled(adapter);
        uint256 current = IYieldAdapter(adapter).totalAssets();
        uint256 moved;
        if (targetAssets > current) {
            uint256 needed = targetAssets - current;
            if (usdg.balanceOf(address(this)) < needed) revert Errors.InsufficientLiquidity();
            usdg.safeTransfer(adapter, needed);
            IYieldAdapter(adapter).deposit(needed);
            moved = needed;
        } else if (targetAssets < current) {
            uint256 back = current - targetAssets;
            moved = IYieldAdapter(adapter).withdraw(back, address(this));
        }
        emit Rebalanced(adapter, targetAssets, moved);
    }

    // ---- Harvest -----------------------------------------------------------

    /// @inheritdoc ITreasury
    function harvest() external nonReentrant returns (uint256 toDistributor) {
        uint256 tcv = totalCollateralValue();
        uint256 liab = totalSeniorLiabilities();
        uint256 floor = liab > hwm ? liab : hwm;

        if (tcv <= floor) {
            hwm = tcv;
            return 0;
        }
        uint256 gross = tcv - floor;
        uint256 perfFee = (gross * performanceFeeBps) / 10_000;
        toDistributor = gross - perfFee;

        _ensureIdle(gross);

        if (perfFee > 0) {
            usdg.safeTransfer(perfFeeReceiver, perfFee);
        }
        if (toDistributor > 0) {
            address dist = rwax.yieldDistributor();
            usdg.safeTransfer(dist, toDistributor);
            (bool ok,) = dist.call(abi.encodeWithSignature("push(uint256)", toDistributor));
            ok; // distributor can pull later if push fails
        }
        hwm = totalCollateralValue();
        emit Harvested(gross, perfFee, toDistributor);
    }

    // ---- Internals ---------------------------------------------------------

    function _ensureIdle(uint256 amount) internal {
        uint256 idle = usdg.balanceOf(address(this));
        if (idle >= amount) return;
        uint256 needed = amount - idle;

        uint256 n = adapters.length;
        for (uint256 i; i < n && needed > 0; ++i) {
            IYieldAdapter a = IYieldAdapter(adapters[i]);
            uint256 avail = a.maxWithdraw();
            if (avail == 0) continue;
            uint256 take = avail < needed ? avail : needed;
            uint256 got = a.withdraw(take, address(this));
            needed = needed > got ? needed - got : 0;
        }
        if (needed > 0) revert Errors.InsufficientLiquidity();
    }

    // ---- Governance --------------------------------------------------------

    function setPerformanceFee(uint16 newBps) external onlyGovernor {
        if (newBps > MAX_PERF_FEE_BPS) revert Errors.InvalidConfig();
        emit PerformanceFeeUpdated(performanceFeeBps, newBps);
        performanceFeeBps = newBps;
    }

    function setPerfFeeReceiver(address r) external onlyGovernor {
        if (r == address(0)) revert Errors.ZeroAddress();
        perfFeeReceiver = r;
    }

    function adaptersLength() external view returns (uint256) { return adapters.length; }
    function usdgDecimals() external view returns (uint8) { return _usdgDecimals; }
}
