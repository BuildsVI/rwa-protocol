// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LiquidityManager, INonfungiblePositionManager}
    from "../src/periphery/LiquidityManager.sol";

/// @title  ReseedLP
/// @notice Deploys a replacement LiquidityManager so the launch position can be
///         rebuilt.
///
/// @dev    WHY THIS EXISTS
///         `LiquidityManager.seed()` reverts `AlreadySeeded` once `tokenId != 0`,
///         and `emergencyRemoveLiquidity()` deliberately does not reset it — the
///         custodian is single-use by design, so that "the LP was withdrawn"
///         is a permanent, visible fact rather than something that can be
///         quietly undone. Rebuilding therefore means a new custodian.
///
///         WHAT WENT WRONG THE FIRST TIME
///         The launch seeded a ±20% concentrated position. That is the right
///         shape for an asset that trades around a known price and the wrong
///         one for a token expected to move: the band absorbed only 0.087 ETH
///         of buying before price left the range, at which point active
///         liquidity is exactly zero and the market stops existing. Full range
///         with the same 1 ETH absorbs 10 ETH of buying and survives a 100x,
///         because x*y=k has liquidity at every price.
///
///         Run with LP_BAND_PCT=full. The fee tier moves to 1% at the same
///         time: launch tokens trade on volatility, and 1% collects 3.3x what
///         0.3% does on the same volume, all of it routed to the FeeSplitter
///         and on to sRWAX stakers.
contract ReseedLP is Script {
    function run() external {
        string memory depPath = vm.envString("DEPLOYMENT_JSON");
        string memory j = vm.readFile(depPath);

        address rwax     = vm.parseJsonAddress(j, ".rwax");
        address weth     = vm.parseJsonAddress(j, ".weth");
        address npm      = vm.envAddress("UNISWAP_V3_NPM");
        address governor = vm.envAddress("GOVERNOR_ADDRESS");
        address guardian = vm.envAddress("GUARDIAN_ADDRESS");
        address splitter = vm.parseJsonAddress(j, ".feeSplitter");

        uint24 feeTier = uint24(vm.envOr("LP_FEE_TIER", uint256(10000)));
        uint64 window  = uint64(vm.envOr("LP_EMERGENCY_HOURS", uint256(72))) * 1 hours;
        // Defaults to the governor: an emergency exit that pays into a
        // timelocked contract is not an exit.
        address recovery = vm.envOr("LP_RECOVERY_RECEIVER", governor);

        (address t0, address t1) = rwax < weth ? (rwax, weth) : (weth, rwax);

        vm.startBroadcast();
        LiquidityManager lm = new LiquidityManager(
            INonfungiblePositionManager(npm),
            IERC20(t0),
            IERC20(t1),
            feeTier,
            governor,
            guardian,
            recovery,
            splitter,
            uint64(block.timestamp) + window
        );
        vm.stopBroadcast();

        console2.log("new LiquidityManager:", address(lm));
        console2.log("  fee tier:", feeTier);
        console2.log("  recoveryReceiver:", recovery);
        console2.log("  emergency window (h):", window / 1 hours);
    }
}
