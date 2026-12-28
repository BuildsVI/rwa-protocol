// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Faithful WETH9 mock: `deposit()` wraps native ETH 1:1 and
///         `withdraw()` unwraps it, exactly as the real contract on Robinhood
///         Chain does (verified on a fork in `test/foundry/fork/EthZapFork.t.sol`).
///
///         Previously the unit suite used a plain `MockERC20` in the WETH slot,
///         which meant every native-ETH path in the protocol — now the primary
///         way users arrive — went untested.
contract MockWETH9 is ERC20 {
    error EthTransferFailed();

    constructor() ERC20("Wrapped Ether", "WETH") {}

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    receive() external payable {
        _mint(msg.sender, msg.value);
    }
}
