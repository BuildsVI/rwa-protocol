// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {IERC20}         from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626}       from "@openzeppelin/contracts/interfaces/IERC4626.sol";

import {ERC4626Adapter} from "../../../src/support/adapters/ERC4626Adapter.sol";

/// @dev Minimal stand-in for RWAX: the adapter only ever calls `treasury()`.
contract TreasuryStub {
    address public treasury;
    constructor(address t) { treasury = t; }
}

/// @title  YieldVaultFork
/// @notice Proves the senior yield venue is real, by running the adapter against
///         the LIVE vault on Robinhood Chain rather than a mock.
///
///         The pre-launch audit recorded "no MetaMorpho USDG vault confirmed on
///         Robinhood Chain" and suggested `syrupUSDG` as an alternative. Both
///         claims were wrong: syrupUSDG reverts on every ERC-4626 call (it is a
///         plain ERC-20 on this chain), while Spark Savings USDG is a genuine,
///         deep ERC-4626 over USDG that nothing in the repo had found.
///
///         Skipped automatically when ROBINHOOD_RPC_URL is unset, so the default
///         suite stays hermetic.
contract YieldVaultForkTest is Test {
    address constant USDG    = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address constant SPUSDG  = 0xde770c84FE66E063336b31737cFE9790f18c4087; // Spark Savings USDG
    address constant SYRUP   = 0x40858070814a57FdF33a613ae84fE0a8b4a874f7; // Maple syrupUSDG
    /// @dev A large USDG holder we prank rather than relying on `deal` against a proxy.
    address constant WHALE   = 0x6bEbb110c9BB93D529d1EAB51D44bcf49ae585D5;

    address internal treasury = makeAddr("treasury");
    ERC4626Adapter internal adapter;

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);

        TreasuryStub rwax = new TreasuryStub(treasury);
        adapter = new ERC4626Adapter(address(rwax), SPUSDG, USDG, "spark-savings-usdg");
    }

    modifier onlyFork() {
        if (address(adapter) == address(0)) {
            console2.log("ROBINHOOD_RPC_URL unset - skipping fork test");
            return;
        }
        _;
    }

    /// @notice The vault the launch is configured against is a real ERC-4626 over USDG.
    function test_VaultIsRealAndDenominatedInUSDG() public onlyFork {
        assertEq(IERC4626(SPUSDG).asset(), USDG, "vault asset must be USDG");
        assertGt(IERC4626(SPUSDG).totalAssets(), 1_000_000e6, "vault must hold real size");
        assertGt(IERC4626(SPUSDG).maxDeposit(address(adapter)), 1_000_000e6, "must accept our size");

        // Share price above par is what "this venue actually pays yield" looks like.
        assertGt(IERC4626(SPUSDG).convertToAssets(1e6), 1e6, "shares must have accrued");
    }

    /// @notice The alternative the audit recommended is NOT a vault. Guard the claim
    ///         so nobody re-enables it on the strength of that note.
    function test_SyrupUsdgIsNotAnERC4626() public onlyFork {
        (bool ok,) = SYRUP.staticcall(abi.encodeWithSignature("asset()"));
        assertFalse(ok, "syrupUSDG unexpectedly answers asset() - re-evaluate");
    }

    /// @notice Deposit -> accrue -> withdraw against the live vault.
    function test_AdapterRoundTripsAgainstLiveVault() public onlyFork {
        uint256 amount = 25_000e6;
        require(IERC20(USDG).balanceOf(WHALE) >= amount, "whale drained; pick another holder");

        // Treasury transfers USDG to the adapter, then calls deposit().
        vm.prank(WHALE);
        IERC20(USDG).transfer(address(adapter), amount);

        vm.prank(treasury);
        adapter.deposit(amount);

        // ERC-4626 rounds down on deposit; allow a wei of dust.
        assertApproxEqAbs(adapter.totalAssets(), amount, 2, "assets credited");
        assertEq(IERC20(USDG).balanceOf(address(adapter)), 0, "USDG fully supplied");
        assertGt(adapter.maxWithdraw(), 0, "must be liquid");

        // Withdraw everything back to the Treasury.
        uint256 avail = adapter.maxWithdraw();
        vm.prank(treasury);
        uint256 got = adapter.withdraw(avail, treasury);

        assertEq(IERC20(USDG).balanceOf(treasury), got, "treasury received the USDG");
        assertApproxEqAbs(got, amount, 10, "round trip is ~lossless");
    }

    /// @notice Only the Treasury may move money.
    function test_OnlyTreasuryCanDepositOrWithdraw() public onlyFork {
        vm.prank(WHALE);
        IERC20(USDG).transfer(address(adapter), 1_000e6);

        vm.expectRevert();
        adapter.deposit(1_000e6);

        vm.expectRevert();
        adapter.withdraw(1, address(this));
    }

    /// @notice A vault whose asset is not USDG must be rejected at construction.
    function test_ConstructorRejectsWrongAsset() public onlyFork {
        TreasuryStub rwax = new TreasuryStub(treasury);
        vm.expectRevert();
        new ERC4626Adapter(address(rwax), SPUSDG, address(0xdead), "bad-asset");
    }
}
