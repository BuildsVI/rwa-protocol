// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title  IWETH9
/// @notice Canonical wrapped-ether surface, plus the ERC-20 it already is.
///
/// @dev    On Robinhood Chain the gas token IS ether, and
///         `0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73` is a genuine WETH9:
///         `deposit()` wraps the chain's native ETH and `withdraw()` unwraps it.
///         Verified on a mainnet fork in `test/foundry/fork/EthZapFork.t.sol`.
///
///         This matters because WETH — not USDG — is what this chain actually
///         trades against, so every user-facing entry and exit in the protocol
///         is denominated in native ETH and passes through this interface.
interface IWETH9 is IERC20 {
    /// @notice Wrap `msg.value` of native ETH into WETH held by the caller.
    function deposit() external payable;

    /// @notice Burn `amount` WETH and return that much native ETH to the caller.
    function withdraw(uint256 amount) external;
}
