// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable}          from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable}           from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step}      from "@openzeppelin/contracts/access/Ownable2Step.sol";

import {IUSDR}   from "../interfaces/IUSDR.sol";
import {IsUSDR}  from "../interfaces/IsUSDR.sol";

/// @title  Issuer (RWA edition)
/// @notice User-facing wrapper for minting/redeeming USDR and zapping in/out
///         of sUSDR. USDR primary mint is whitelist-gated at the core level;
///         governance whitelists this Issuer so end users can access the
///         protocol through it.
///
/// @dev    Functions exposed:
///         - depositUSDG(usdgIn, receiver, minSharesOut)     — zap into sUSDR
///         - mintUSDR(usdgIn, receiver, minUsdrOut)          — bare mint
///         - redeemUSDR(usdrIn, receiver, minUsdgOut)        — bare redeem
///
/// @dev    Balance-less at rest: every public function is transfer-in →
///         process → transfer-out atomic. No internal balance tracking.
contract Issuer is Ownable2Step, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // ---- Immutables --------------------------------------------------------
    IERC20  public immutable usdg;
    IUSDR   public immutable usdr;
    IsUSDR  public immutable susdr;

    // ---- Events ------------------------------------------------------------
    event ZapDeposited(address indexed user, address indexed receiver, uint256 usdgIn, uint256 usdrMinted, uint256 sharesOut);
    event Minted(address indexed user, address indexed receiver, uint256 usdgIn, uint256 usdrOut);
    event Redeemed(address indexed user, address indexed receiver, uint256 usdrIn, uint256 usdgOut);

    // ---- Errors ------------------------------------------------------------
    error ZeroAmount();
    error SlippageShares(uint256 got, uint256 min);
    error SlippageUsdg(uint256 got, uint256 min);

    constructor(IERC20 _usdg, IUSDR _usdr, IsUSDR _susdr, address _owner) Ownable(_owner) {
        usdg  = _usdg;
        usdr  = _usdr;
        susdr = _susdr;

        // One-time approvals to core contracts (canonical addresses at deploy).
        IERC20(address(_usdg)).forceApprove(address(_usdr),  type(uint256).max);
        IERC20(address(_usdr)).forceApprove(address(_susdr), type(uint256).max);
    }

    // =========================================================================
    //                             DEPOSIT / EARN
    // =========================================================================

    /// @notice Zap: USDG in → USDR minted → sUSDR shares to receiver.
    function depositUSDG(uint256 usdgIn, address receiver, uint256 minSharesOut)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 usdrMinted, uint256 sharesOut)
    {
        if (usdgIn == 0) revert ZeroAmount();
        IERC20(address(usdg)).safeTransferFrom(msg.sender, address(this), usdgIn);

        // Mint USDR to self, then deposit to sUSDR for receiver.
        usdrMinted = usdr.mint(usdgIn, 0, address(this));
        sharesOut  = susdr.deposit(usdrMinted, receiver);

        if (sharesOut < minSharesOut) revert SlippageShares(sharesOut, minSharesOut);
        emit ZapDeposited(msg.sender, receiver, usdgIn, usdrMinted, sharesOut);
    }

    // =========================================================================
    //                             MINT / REDEEM (bare)
    // =========================================================================

    function mintUSDR(uint256 usdgIn, address receiver, uint256 minUsdrOut)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 usdrOut)
    {
        if (usdgIn == 0) revert ZeroAmount();
        IERC20(address(usdg)).safeTransferFrom(msg.sender, address(this), usdgIn);
        usdrOut = usdr.mint(usdgIn, minUsdrOut, receiver);
        emit Minted(msg.sender, receiver, usdgIn, usdrOut);
    }

    function redeemUSDR(uint256 usdrIn, address receiver, uint256 minUsdgOut)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 usdgOut)
    {
        if (usdrIn == 0) revert ZeroAmount();
        IERC20(address(usdr)).safeTransferFrom(msg.sender, address(this), usdrIn);
        usdgOut = usdr.redeem(usdrIn, minUsdgOut, receiver);
        if (usdgOut < minUsdgOut) revert SlippageUsdg(usdgOut, minUsdgOut);
        emit Redeemed(msg.sender, receiver, usdrIn, usdgOut);
    }

    // =========================================================================
    //                             QUOTES
    // =========================================================================

    function quoteDeposit(uint256 usdgIn) external view returns (uint256 usdrOut, uint256 sharesOut) {
        usdrOut   = usdr.quoteMint(usdgIn);
        sharesOut = susdr.previewDeposit(usdrOut);
    }

    function quoteRedeem(uint256 usdrIn) external view returns (uint256 usdgOut) {
        usdgOut = usdr.quoteRedeem(usdrIn);
    }

    // =========================================================================
    //                             ADMIN
    // =========================================================================

    function pause()   external onlyOwner { _pause();   }
    function unpause() external onlyOwner { _unpause(); }

    /// @notice Sweep accidental balances back to owner. Issuer is balance-less
    ///         at rest, so any non-zero balance is an accident.
    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        token.safeTransfer(to, amount);
    }
}
