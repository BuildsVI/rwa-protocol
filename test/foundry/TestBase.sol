// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test}               from "forge-std/Test.sol";
import {IERC20}             from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

// Protocol
import {RWAX}               from "../../src/core/RWAX.sol";
import {USDR}               from "../../src/core/USDR.sol";
import {sUSDR}              from "../../src/core/sUSDR.sol";
import {Treasury}           from "../../src/core/Treasury.sol";
import {YieldDistributor}   from "../../src/engine/YieldDistributor.sol";
import {PegController}      from "../../src/engine/PegController.sol";
import {JuniorATM}          from "../../src/engine/JuniorATM.sol";
import {NAVOracle}          from "../../src/support/NAVOracle.sol";
import {Buffer}             from "../../src/support/Buffer.sol";
import {ERC4626Adapter}     from "../../src/support/adapters/ERC4626Adapter.sol";

// Mocks
import {MockERC20}          from "../mocks/MockERC20.sol";
import {MockAggregator}     from "../mocks/MockAggregator.sol";
import {MockMetaMorpho}     from "../mocks/MockMetaMorpho.sol";
import {MockSwapRouter}     from "../mocks/MockSwapRouter.sol";

/// @title  TestBase
/// @notice Base contract every unit / integration / attack test inherits from.
///         Deploys the full 11-module protocol the same way script/Deploy.s.sol does, using
///         mocks for USDG, Chainlink feed, Uniswap router and MetaMorpho vault.
///
/// @dev    Fixed setup (all tests get this):
///           - USDG: 6-decimal MockERC20 (matches Paxos USDG on RH)
///           - USDG/USD feed: MockAggregator at $1 (8 decimals)
///           - Router: MockSwapRouter with a RWAX/USDG rate configured. Unit
///             tests use a direct pair for simplicity; the live topology routes
///             RWAX through WETH and is covered in test/foundry/fork/.
///           - Morpho vault: MockMetaMorpho attached to Treasury (weight 0)
///           - Governor: `gov` (this test contract can `vm.prank(gov)`)
///           - Guardian: `guardian`
///           - Whitelisted primary-mint minter: `minter` (arb / MM stand-in)
///           - Initial RWAX supply: 1_000_000e18 seeded to `treasurySeed` addr
///           - PegController: 4h epoch, initial dividend 700 bps (7%)
///           - JuniorATM: 4h epoch, epochIssueCap = 1_000e18 RWAX
///           - sUSDR: cooldown 7 days, vesting 14 days
///           - Buffer target: 12 months, USDG-denominated
abstract contract TestBase is Test {
    // ---- Actors ------------------------------------------------------------
    address internal gov          = address(0xC0DE1);
    address internal guardian     = address(0xC0DE2);
    address internal perfFeeRecv  = address(0xC0DE3);
    address internal treasurySeed = address(0xC0DE4);

    address internal minter       = address(0xA11CE); // whitelisted primary-mint
    address internal alice        = address(0xA11CE1);
    address internal bob          = address(0xB0B);
    address internal carol        = address(0xCAAA);
    address internal keeper       = address(0xF00D);

    // ---- Mocks -------------------------------------------------------------
    MockERC20        internal usdg;
    MockAggregator   internal usdgFeed;
    MockSwapRouter   internal router;
    MockMetaMorpho   internal yieldVault;

    // ---- Protocol ----------------------------------------------------------
    RWAX             internal rwax;
    USDR             internal usdr;
    sUSDR            internal susdr;
    Treasury         internal treasury;
    YieldDistributor internal distributor;
    PegController    internal peg;
    JuniorATM        internal atm;
    NAVOracle        internal oracle;
    Buffer           internal buffer;
    ERC4626Adapter   internal yieldAdapter;

    // ---- Constants (test knobs) --------------------------------------------
    uint16 internal constant INITIAL_DIVIDEND_BPS = 700;
    uint64 internal constant PEG_EPOCH            = 4 hours;
    uint64 internal constant ATM_EPOCH            = 4 hours;
    uint256 internal constant ATM_ISSUE_CAP       = 1_000e18;
    uint64 internal constant COOLDOWN             = 7 days;
    uint64 internal constant VESTING              = 14 days;
    uint16 internal constant BUFFER_MONTHS        = 12;

    uint256 internal constant SEED_RWAX = 1_000_000e18;

    function setUp() public virtual {
        // Deploy mocks.
        usdg     = new MockERC20("Global Dollar", "USDG", 6);
        usdgFeed = new MockAggregator(8, "USDG/USD", 1e8); // $1 at 8-dec
        router   = new MockSwapRouter();
        yieldVault = new MockMetaMorpho(IERC20(address(usdg)));

        // Deploy the core exactly as script/Deploy.s.sol does.
        //
        // This used to go through `ProtocolFactory`, a single contract that
        // deployed and wired everything atomically. That contract compiled to
        // 112KB and Robinhood Chain rejects it outright ("max code size
        // exceeded"), so it was removed. Mirroring the script's sequence here
        // keeps the suite testing the deployment that actually ships.
        rwax = new RWAX("RWA Junior", "RWAX", address(this), guardian);

        treasury = new Treasury(address(rwax), address(usdg), perfFeeRecv);
        usdr     = new USDR("USDR", "USDR", address(rwax), address(usdg));
        susdr    = new sUSDR("Staked USDR", "sUSDR", address(rwax), IERC20(address(usdr)), COOLDOWN, VESTING);

        oracle = new NAVOracle(address(rwax), address(usdgFeed));
        buffer = new Buffer(address(rwax), address(usdg), BUFFER_MONTHS);
        yieldAdapter = new ERC4626Adapter(address(rwax), address(yieldVault), address(usdg), "mock-vault");

        distributor = new YieldDistributor(address(rwax), address(usdg));
        peg         = new PegController(address(rwax), PEG_EPOCH, INITIAL_DIVIDEND_BPS);
        atm         = new JuniorATM(address(rwax), address(usdg), address(router), ATM_EPOCH, ATM_ISSUE_CAP);

        rwax.registerModule(rwax.TREASURY(),          address(treasury));
        rwax.registerModule(rwax.USDR(),              address(usdr));
        rwax.registerModule(rwax.SUSDR(),             address(susdr));
        rwax.registerModule(rwax.YIELD_DISTRIBUTOR(), address(distributor));
        rwax.registerModule(rwax.PEG_CONTROLLER(),    address(peg));
        rwax.registerModule(rwax.JUNIOR_ATM(),        address(atm));
        rwax.registerModule(rwax.NAV_ORACLE(),        address(oracle));
        rwax.registerModule(rwax.BUFFER(),            address(buffer));

        usdr.setWhitelist(address(distributor), true);
        treasury.addAdapter(address(yieldAdapter), 0);

        address[] memory holders = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        holders[0] = treasurySeed;
        amounts[0] = SEED_RWAX;
        rwax.seedInitialSupply(holders, amounts);
        rwax.finalize();
        rwax.setGovernor(gov);

        // Whitelist `minter` in USDR so tests can primary-mint.
        vm.prank(gov);
        usdr.setWhitelist(minter, true);

        // The PegController ships with `pokeEnabled=false` so that a fresh
        // deployment cannot advance the peg engine until governance verifies
        // oracles are live. All pre-existing tests were written before that
        // gate existed and expect `poke()` to just work, so we enable it here
        // at test-base level. The dedicated PokeEnabled gate is exercised by
        // targeted tests that disable it explicitly.
        vm.prank(gov);
        peg.setPokeEnabled(true);

        // Configure router rates:
        //   RWAX -> USDG : 1 RWAX (1e18) = 1 USDG (1e6). Mocked "at NAV".
        //   USDC -> USDG, USDT -> USDG at 1:1 in 6-dec each (used by USDRZapper).
        router.setRate(address(rwax), address(usdg), 1e6, 1e18);
        router.setRate(address(usdg), address(rwax), 1e18, 1e6);

        // Warp forward past initial timestamps.
        vm.warp(block.timestamp + 1);
    }

    // ---- Helpers -----------------------------------------------------------

    /// @dev Give `to` some USDG and approve `spender`.
    function fundAndApprove(address to, address spender, uint256 amt) internal {
        usdg.mint(to, amt);
        vm.prank(to);
        usdg.approve(spender, type(uint256).max);
    }

    /// @dev Perform a primary mint of USDR from USDG through the whitelisted `minter`.
    function primaryMint(address receiver, uint256 usdgIn) internal returns (uint256 usdrOut) {
        usdg.mint(minter, usdgIn);
        vm.startPrank(minter);
        usdg.approve(address(usdr), usdgIn);
        usdrOut = usdr.mint(usdgIn, 0, receiver);
        vm.stopPrank();
    }

    /// @dev Refresh the USDG/USD feed so `assertHealthy` doesn't trip on staleness.
    function refreshFeeds() internal {
        usdgFeed.setAnswer(1e8);
    }

    /// @dev Advance the peg epoch so `poke()` isn't rate-limited.
    function advancePegEpoch() internal {
        vm.warp(block.timestamp + PEG_EPOCH + 1);
        refreshFeeds();
    }

    /// @dev Advance an ATM epoch so its per-epoch cap resets.
    function advanceAtmEpoch() internal {
        vm.warp(block.timestamp + ATM_EPOCH + 1);
        refreshFeeds();
    }
}
