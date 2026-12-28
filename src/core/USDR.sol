// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {ERC20}            from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit}      from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {IERC20}           from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata}   from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20}        from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}  from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRWAX}      from "../interfaces/IRWAX.sol";
import {IUSDR}      from "../interfaces/IUSDR.sol";
import {ITreasury}  from "../interfaces/ITreasury.sol";
import {Errors}     from "../lib/Errors.sol";

/// @title  USDR — Senior par-stable token, USDG-backed
/// @notice 1 USDR targets 1 USD of treasury value. Base collateral is USDG,
///         a Paxos-issued fully-backed dollar stablecoin native to Robinhood
///         Chain. Since 1 USDG ≡ 1 USD, mint/redeem accounting is trivial:
///         no cross-asset oracle needed for the base collateral.
/// @dev    Redemption is at the live `redemptionValue` from the Treasury,
///         which may be < par when the treasury is underwater (par-targeting,
///         not par-guarantee). Junior absorbs vol first; senior takes only
///         residual losses.
contract USDR is ERC20, ERC20Permit, IUSDR, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 internal constant WAD = 1e18;

    IRWAX   public immutable rwax;
    IERC20  public immutable usdg;
    uint8   private immutable _usdgDecimals;
    uint256 private immutable _usdgUnit; // 10 ** decimals

    // ---- Access lists ------------------------------------------------------
    mapping(address => bool) public override isWhitelisted;
    mapping(address => bool) public override isDenylisted;

    // ---- Fees & caps -------------------------------------------------------
    uint16 public override mintFeeBps;
    uint16 public override redeemFeeBps;
    uint256 public override mintCap;

    // ---- Modifiers ---------------------------------------------------------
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

    constructor(string memory name_, string memory symbol_, address rwax_, address usdg_)
        ERC20(name_, symbol_)
        ERC20Permit(name_)
    {
        if (rwax_ == address(0) || usdg_ == address(0)) revert Errors.ZeroAddress();
        rwax = IRWAX(rwax_);
        usdg = IERC20(usdg_);
        _usdgDecimals = IERC20Metadata(usdg_).decimals();
        _usdgUnit = 10 ** _usdgDecimals;
        mintFeeBps   = 5;   // 0.05%
        redeemFeeBps = 5;   // 0.05%
        mintCap      = type(uint256).max;
    }

    // ---- Mint / redeem -----------------------------------------------------

    /// @inheritdoc IUSDR
    function mint(uint256 usdgIn, uint256 minUsdrOut, address receiver)
        external
        nonReentrant
        returns (uint256 usdrOut)
    {
        if (!isWhitelisted[msg.sender]) revert Errors.NotWhitelisted(msg.sender);
        if (isDenylisted[receiver])     revert Errors.Denylisted(receiver);
        if (usdgIn == 0)                revert Errors.ZeroAmount();

        // Pull USDG from sender.
        usdg.safeTransferFrom(msg.sender, address(this), usdgIn);

        uint256 feeUsdg = (usdgIn * mintFeeBps) / 10_000;
        uint256 netUsdg = usdgIn - feeUsdg;

        // Forward all USDG (incl. fee) to Treasury — fee stays as TCV, accretive to junior.
        usdg.safeTransfer(address(_treasury()), usdgIn);

        // USDR is 18 decimals; USDG may be 6 or 18. Normalize.
        // usdrOut = netUsdg * 1e18 / usdgUnit
        usdrOut = (netUsdg * WAD) / _usdgUnit;
        if (usdrOut < minUsdrOut) revert Errors.SlippageExceeded(minUsdrOut, usdrOut);
        if (totalSupply() + usdrOut > mintCap) revert Errors.MintCapExceeded();

        _mint(receiver, usdrOut);
        emit Minted(receiver, usdgIn, usdrOut, feeUsdg);
    }

    /// @inheritdoc IUSDR
    function redeem(uint256 usdrIn, uint256 minUsdgOut, address receiver)
        external
        nonReentrant
        returns (uint256 usdgOut)
    {
        if (isDenylisted[msg.sender])  revert Errors.Denylisted(msg.sender);
        if (usdrIn == 0)               revert Errors.ZeroAmount();

        // grossUsdgOut = usdrIn * RV / 1e18   (both in 18-dec USD units)
        // then convert to USDG native units.
        ITreasury t = _treasury();
        uint256 rvUSD = t.redemptionValue();               // 1e18 USD per USDR
        uint256 grossUsd18 = (usdrIn * rvUSD) / WAD;       // 1e18 USD
        uint256 grossUsdg  = (grossUsd18 * _usdgUnit) / WAD;
        uint256 feeUsdg    = (grossUsdg * redeemFeeBps) / 10_000;
        usdgOut            = grossUsdg - feeUsdg;

        if (usdgOut < minUsdgOut) revert Errors.SlippageExceeded(minUsdgOut, usdgOut);

        // Burn first, then pull from Treasury — keeps NAV monotonic.
        _burn(msg.sender, usdrIn);
        t.pull(receiver, usdgOut);
        // Fee stays with the Treasury → accretive to junior NAV.

        emit Redeemed(receiver, usdrIn, usdgOut, feeUsdg);
    }

    // ---- Quotes ------------------------------------------------------------

    function quoteMint(uint256 usdgIn) external view returns (uint256) {
        uint256 net = usdgIn - (usdgIn * mintFeeBps) / 10_000;
        return (net * WAD) / _usdgUnit;
    }

    function quoteRedeem(uint256 usdrIn) external view returns (uint256) {
        uint256 rvUSD      = _treasury().redemptionValue();
        uint256 grossUsd18 = (usdrIn * rvUSD) / WAD;
        uint256 grossUsdg  = (grossUsd18 * _usdgUnit) / WAD;
        return grossUsdg - (grossUsdg * redeemFeeBps) / 10_000;
    }

    function redemptionValue() public view returns (uint256) {
        return _treasury().redemptionValue();
    }

    function usdgDecimals() external view returns (uint8) { return _usdgDecimals; }

    // ---- Internals ---------------------------------------------------------

    function _treasury() internal view returns (ITreasury) {
        return ITreasury(rwax.treasury());
    }

    // ---- Access lists ------------------------------------------------------

    function setWhitelist(address account, bool ok) external onlyGovernor {
        isWhitelisted[account] = ok;
        emit WhitelistUpdated(account, ok);
    }

    function setDenylist(address account, bool ok) external onlyGovernorOrGuardian {
        isDenylisted[account] = ok;
        emit DenylistUpdated(account, ok);
    }

    // ---- Fees & caps -------------------------------------------------------

    function setMintFeeBps(uint16 bps) external onlyGovernor {
        if (bps > 100) revert Errors.InvalidConfig(); // hard upper bound 1%
        emit MintFeeUpdated(mintFeeBps, bps);
        mintFeeBps = bps;
    }

    function setRedeemFeeBps(uint16 bps) external onlyGovernor {
        if (bps > 100) revert Errors.InvalidConfig();
        emit RedeemFeeUpdated(redeemFeeBps, bps);
        redeemFeeBps = bps;
    }

    function setMintCap(uint256 newCap) external onlyGovernor {
        emit MintCapUpdated(mintCap, newCap);
        mintCap = newCap;
    }

    // ---- Transfers --------------------------------------------------------

    /// @dev Block transfers from/to denylisted addresses (OFAC-style guardrail).
    function _update(address from, address to, uint256 value) internal override(ERC20) {
        if (from != address(0) && isDenylisted[from]) revert Errors.Denylisted(from);
        if (to   != address(0) && isDenylisted[to])   revert Errors.Denylisted(to);
        super._update(from, to, value);
    }
}
