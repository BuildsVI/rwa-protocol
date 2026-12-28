// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20}           from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title DistributeRWAX
/// @notice Third-phase deploy script. Runs AFTER BootstrapLP.s.sol.
///
///         After Deploy.s.sol minted 1B RWAX to the deployer, and
///         BootstrapLP.s.sol moved 500M into the RWAX/WETH pool, the
///         deployer still holds the remaining 500M. Sitting on half the
///         supply is a rug-signal even if benign — this script transfers
///         the deployer's ENTIRE remaining RWAX balance to
///         StrategicReserve.
///
///         From that point onward, all issuance must flow through the
///         StrategicReserve queued-proposal path (2-day timelock, 10% per-
///         action cap, public visibility). This is the STRK / MSTR pattern.
///
/// @dev    - We transfer the deployer's ENTIRE remaining balance, not a
///           hardcoded 500M, so this script remains correct even if the
///           bootstrap seed used a different amount due to slippage
///           dust or a manual test transfer.
///         - Requires DEPLOYMENT_JSON in env (same file BootstrapLP wrote).
contract DistributeRWAX is Script {
    string  DEPLOYMENT_JSON;
    address RWAX;
    address STRATEGIC_RESERVE;

    function run() external {
        DEPLOYMENT_JSON = vm.envString("DEPLOYMENT_JSON");
        string memory j = vm.readFile(DEPLOYMENT_JSON);
        RWAX              = vm.parseJsonAddress(j, ".rwax");
        STRATEGIC_RESERVE = vm.parseJsonAddress(j, ".strategicReserve");
        require(RWAX != address(0), "rwax addr missing");
        require(STRATEGIC_RESERVE != address(0), "reserve addr missing");

        address deployer = msg.sender;
        uint256 bal = IERC20(RWAX).balanceOf(deployer);
        require(bal > 0, "deployer holds zero RWAX - did BootstrapLP already run?");

        console2.log("deployer:", deployer);
        console2.log("RWAX to distribute:");
        console2.logUint(bal);
        console2.log("destination (StrategicReserve):", STRATEGIC_RESERVE);

        vm.startBroadcast();
        require(
            IERC20(RWAX).transfer(STRATEGIC_RESERVE, bal),
            "RWAX transfer to reserve failed"
        );
        vm.stopBroadcast();

        // Post-condition: deployer holds zero, reserve holds bal.
        uint256 postDeployer = IERC20(RWAX).balanceOf(deployer);
        uint256 postReserve  = IERC20(RWAX).balanceOf(STRATEGIC_RESERVE);
        console2.log("post deployer bal:");
        console2.logUint(postDeployer);
        console2.log("post reserve  bal:");
        console2.logUint(postReserve);
        require(postDeployer == 0, "deployer bal not zero after transfer");
    }
}
