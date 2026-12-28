// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title  IUSDR
/// @notice USDR is the senior par-stable token of the RWAX system. 1 USDR
///         targets 1 USD of treasury value. Base collateral is USDG (Paxos-
///         issued dollar stablecoin native to Robinhood Chain).
interface IUSDR is IERC20 {
    // ---- Primary market ----------------------------------------------------

    /// @notice Mint USDR by depositing USDG. Only whitelisted addresses (arbs / MMs).
    /// @param  usdgIn      Amount of USDG the caller is depositing.
    /// @param  minUsdrOut  Minimum USDR expected; reverts if not met.
    /// @return usdrOut     USDR minted.
    function mint(uint256 usdgIn, uint256 minUsdrOut, address receiver) external returns (uint256 usdrOut);

    /// @notice Redeem USDR for USDG at the current redemption value.
    /// @param  usdrIn      USDR to burn.
    /// @param  minUsdgOut  Minimum USDG expected.
    /// @return usdgOut     USDG paid to receiver.
    function redeem(uint256 usdrIn, uint256 minUsdgOut, address receiver) external returns (uint256 usdgOut);

    function quoteMint(uint256 usdgIn) external view returns (uint256);
    function quoteRedeem(uint256 usdrIn) external view returns (uint256);

    /// @notice Per-USDR redemption value (USD, 1e18).
    function redemptionValue() external view returns (uint256);

    // ---- Access lists ------------------------------------------------------
    function setWhitelist(address account, bool ok) external;
    function setDenylist(address account, bool ok) external;
    function isWhitelisted(address account) external view returns (bool);
    function isDenylisted(address account) external view returns (bool);

    // ---- Fees & caps -------------------------------------------------------
    function setMintFeeBps(uint16 bps) external;
    function setRedeemFeeBps(uint16 bps) external;
    function setMintCap(uint256 newCap) external;

    function mintFeeBps() external view returns (uint16);
    function redeemFeeBps() external view returns (uint16);
    function mintCap() external view returns (uint256);

    // ---- Events -----------------------------------------------------------
    event Minted(address indexed receiver, uint256 usdgIn, uint256 usdrOut, uint256 feeUsdg);
    event Redeemed(address indexed receiver, uint256 usdrIn, uint256 usdgOut, uint256 feeUsdg);
    event WhitelistUpdated(address indexed account, bool ok);
    event DenylistUpdated(address indexed account, bool ok);
    event MintFeeUpdated(uint16 oldBps, uint16 newBps);
    event RedeemFeeUpdated(uint16 oldBps, uint16 newBps);
    event MintCapUpdated(uint256 oldCap, uint256 newCap);
}
