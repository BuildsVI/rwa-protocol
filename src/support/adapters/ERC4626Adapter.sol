// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}    from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC4626}  from "@openzeppelin/contracts/interfaces/IERC4626.sol";

import {IYieldAdapter} from "../../interfaces/IYieldAdapter.sol";
import {IRWAX}         from "../../interfaces/IRWAX.sol";
import {Errors}        from "../../lib/Errors.sol";

/// @title  ERC4626Adapter
/// @notice Supplies Treasury USDG into any ERC-4626 vault denominated in USDG.
///         The vault shares are held by the adapter; only the Treasury may
///         deposit or withdraw.
///
/// @dev    This adapter is deliberately venue-agnostic — it touches nothing
///         beyond the ERC-4626 surface, so the same code serves Spark Savings,
///         a MetaMorpho vault, or any future USDG vault. The venue is a
///         constructor argument and the Treasury can run several at once with
///         independent weights, so concentration is a governance choice rather
///         than something welded into the code.
///
///         `totalAssets()` reports USDG-denominated NAV via `convertToAssets`.
///         Withdrawals honour the vault's own `maxWithdraw` so a venue with
///         tight liquidity degrades to a partial fill instead of reverting.
contract ERC4626Adapter is IYieldAdapter {
    using SafeERC20 for IERC20;

    IRWAX    public immutable rwax;
    IERC20   public immutable usdg;
    IERC4626 public immutable vault;

    string private _name;

    modifier onlyTreasury() {
        if (msg.sender != rwax.treasury()) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    constructor(address rwax_, address vault_, address usdg_, string memory name_) {
        if (rwax_ == address(0) || vault_ == address(0) || usdg_ == address(0)) {
            revert Errors.ZeroAddress();
        }
        // The vault's underlying asset MUST be USDG, or Treasury NAV accounting
        // would be denominated in something the rest of the protocol cannot price.
        if (IERC4626(vault_).asset() != usdg_) revert Errors.InvalidConfig();

        rwax  = IRWAX(rwax_);
        usdg  = IERC20(usdg_);
        vault = IERC4626(vault_);
        _name = name_;

        // Pre-approve the vault to pull USDG on every deposit.
        IERC20(usdg_).forceApprove(vault_, type(uint256).max);
    }

    function asset() external view returns (address) { return address(usdg); }
    function name()  external view returns (string memory) { return _name; }

    /// @notice USDG-denominated NAV = share balance converted to assets.
    function totalAssets() public view returns (uint256) {
        uint256 shares = vault.balanceOf(address(this));
        if (shares == 0) return 0;
        return vault.convertToAssets(shares);
    }

    /// @inheritdoc IYieldAdapter
    function deposit(uint256 amount) external onlyTreasury {
        if (amount == 0) revert Errors.ZeroAmount();
        // ERC-4626: shares minted to this adapter.
        vault.deposit(amount, address(this));
    }

    /// @inheritdoc IYieldAdapter
    function withdraw(uint256 amount, address to) external onlyTreasury returns (uint256 withdrawn) {
        if (amount == 0) revert Errors.ZeroAmount();
        // Clamp to what the vault will honour to avoid partial-fill reverts.
        uint256 cap  = vault.maxWithdraw(address(this));
        uint256 want = amount > cap ? cap : amount;
        if (want == 0) revert Errors.InsufficientLiquidity();
        // ERC-4626: burn shares from this adapter, send USDG to `to`.
        vault.withdraw(want, to, address(this));
        withdrawn = want;
    }

    /// @notice Best-effort withdrawable USDG right now (the vault's own view).
    function maxWithdraw() external view returns (uint256) {
        return vault.maxWithdraw(address(this));
    }
}
