// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test}        from "forge-std/Test.sol";
import {RWAXStaking} from "../../../src/periphery/RWAXStaking.sol";
import {MockERC20}   from "../../mocks/MockERC20.sol";
import {IERC20}      from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract RWAXStakingTest is Test {
    MockERC20   rwax;
    MockERC20   usdg;
    RWAXStaking staking;

    address owner       = address(this);
    address distributor = address(0xD);
    address alice       = address(0xA);
    address bob         = address(0xB);

    function setUp() public {
        rwax    = new MockERC20("RWAX", "RWAX", 18);
        usdg    = new MockERC20("USDG", "USDG", 6);
        staking = new RWAXStaking(IERC20(rwax), IERC20(usdg), owner, distributor, 7 days);

        rwax.mint(alice, 1_000e18);
        rwax.mint(bob,   1_000e18);
        vm.prank(alice); rwax.approve(address(staking), type(uint256).max);
        vm.prank(bob);   rwax.approve(address(staking), type(uint256).max);
    }

    function testStakeMintsReceipt() public {
        vm.prank(alice); staking.stake(100e18);
        assertEq(staking.balanceOf(alice), 100e18);
        assertEq(rwax.balanceOf(address(staking)), 100e18);
    }

    function testReceiptIsNonTransferable() public {
        vm.prank(alice); staking.stake(100e18);
        vm.prank(alice);
        vm.expectRevert(bytes("sRWAX non-transferable"));
        staking.transfer(bob, 1e18);
    }

    function testRewardsAccrue() public {
        vm.prank(alice); staking.stake(100e18);

        // Fund + notify
        usdg.mint(address(staking), 7_000e6);
        vm.prank(distributor); staking.notifyRewardAmount(7_000e6);

        vm.warp(block.timestamp + 7 days);

        uint256 earned = staking.earned(alice);
        // Synthetix accounting truncates twice: `rewardRate = amount / duration`
        // drops the sub-wei-per-second remainder, and that loss is then
        // multiplied back up over the whole window. With 6-decimal USDG the
        // worst case is `duration` units — here 604800 / 1e6 USDG ≈ $0.60 on a
        // $7,000 stream (~0.0064%). Dust is stranded in the contract, never
        // over-paid, so the invariant that matters is `earned <= notified`.
        assertLe(earned, 7_000e6, "must never over-pay the notified amount");
        assertApproxEqRel(earned, 7_000e6, 1e14, "alice should earn ~all rewards"); // 0.01%

        vm.prank(alice); staking.claim();
        assertEq(usdg.balanceOf(alice), earned, "claim pays exactly what was earned");
        assertApproxEqRel(usdg.balanceOf(alice), 7_000e6, 1e14);
    }

    function testStakeForByZapper() public {
        rwax.mint(bob, 1e18);
        vm.prank(bob); rwax.approve(address(staking), type(uint256).max);
        vm.prank(bob); staking.stakeFor(alice, 1e18);
        assertEq(staking.balanceOf(alice), 1e18);
    }

    function testRescueRespectsCommittedRewards() public {
        usdg.mint(address(staking), 10_000e6);
        vm.prank(distributor); staking.notifyRewardAmount(7_000e6);

        // 3000e6 above committed stream should be rescuable.
        staking.rescue(IERC20(address(usdg)), owner, 3_000e6);

        // Overdrawing the committed stream reverts.
        vm.expectRevert(RWAXStaking.RewardTooHigh.selector);
        staking.rescue(IERC20(address(usdg)), owner, 5_000e6);
    }

    function testCannotRescueStakingToken() public {
        vm.expectRevert(RWAXStaking.ZeroAmount.selector);
        staking.rescue(IERC20(address(rwax)), owner, 1);
    }
}
