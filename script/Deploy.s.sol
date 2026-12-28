// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {RWAX}             from "../src/core/RWAX.sol";
import {USDR}             from "../src/core/USDR.sol";
import {sUSDR}            from "../src/core/sUSDR.sol";
import {Treasury}         from "../src/core/Treasury.sol";
import {NAVOracle}        from "../src/support/NAVOracle.sol";
import {Buffer}           from "../src/support/Buffer.sol";
import {ERC4626Adapter}   from "../src/support/adapters/ERC4626Adapter.sol";
import {StockBasketAdapter} from "../src/support/adapters/StockBasketAdapter.sol";
import {YieldDistributor} from "../src/engine/YieldDistributor.sol";
import {PegController}    from "../src/engine/PegController.sol";
import {JuniorATM}        from "../src/engine/JuniorATM.sol";
import {FeeSplitter}      from "../src/periphery/FeeSplitter.sol";
import {RWAXStaking}      from "../src/periphery/RWAXStaking.sol";
import {StrategicReserve} from "../src/treasury/StrategicReserve.sol";
import {LiquidityManager, INonfungiblePositionManager} from "../src/periphery/LiquidityManager.sol";
import {Issuer}           from "../src/periphery/Issuer.sol";
import {RWAXZapper, IRWAXStakingMin} from "../src/periphery/RWAXZapper.sol";
import {USDRZapper}       from "../src/periphery/USDRZapper.sol";
import {UniswapV3TwapProvider} from "../src/support/UniswapV3TwapProvider.sol";
import {IUniswapV3Router} from "../src/interfaces/external/IUniswapV3Router.sol";
import {IWETH9}           from "../src/interfaces/external/IWETH9.sol";
import {IUSDR}            from "../src/interfaces/IUSDR.sol";
import {IsUSDR}           from "../src/interfaces/IsUSDR.sol";
import {IRWAX}            from "../src/interfaces/IRWAX.sol";
import {IERC20}           from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IUSDRAdmin {
    function setWhitelist(address account, bool ok) external;
}

/// @notice One-shot deploy script for RH Chain (mainnet + testnet).
///
/// @dev    Reads all external addresses from environment. Failing to set any
///         required env var reverts before any tx is broadcast.
///
///         This script leaves the protocol WIRED but IDLE:
///           - every contract deployed and cross-registered,
///           - USDR mint whitelist granted to Issuer and USDRZapper (without
///             which no user can ever mint — the core mint is whitelist-gated),
///           - RWAXStaking.distributor set to the FeeSplitter (without which
///             FeeSplitter.distribute() reverts NotDistributor forever),
///           - PegController.poke() still disabled, JuniorATM still unable to
///             fire (no TWAP route yet, no pool yet).
///
///         Liquidity, the TWAP route, the equity basket and the peg engine are
///         turned on afterwards by BootstrapLP.s.sol and Configure.s.sol. That
///         split is deliberate: the pool has to exist before the TWAP provider
///         can be pointed at it, and the oracle has to be live before the peg
///         engine is allowed to act on it.
contract Deploy is Script {
    // ---- External addresses (from env) -------------------------------------
    address USDG;
    address WETH;
    uint24  LP_FEE_TIER; // Uniswap V3 fee tier of the RWAX/WETH launch pool
    address USDG_USD_FEED;
    address UNISWAP_V3_ROUTER;
    address UNISWAP_V3_NPM;
    address YIELD_VAULT; // ERC-4626 USDG vault; may be 0

    // ---- Governance (from env) ---------------------------------------------
    address GOVERNOR;
    address GUARDIAN;
    address PERF_FEE_RECEIVER; // usually StrategicReserve, deployed first
    address OPS_RECEIVER;

    // ---- Parameters --------------------------------------------------------
    uint64  constant PEG_EPOCH_LENGTH   = 4 hours;
    uint16  constant INITIAL_DIVIDEND_BPS = 700; // 7% APR base
    uint64  constant ATM_EPOCH_LENGTH   = 4 hours;
    uint256 constant ATM_EPOCH_ISSUE_CAP = 100_000e18;
    uint64  constant SUSDR_COOLDOWN     = 7 days;
    uint64  constant SUSDR_VESTING      = 14 days;
    uint16  constant BUFFER_TARGET_MONTHS = 12;

    // FeeSplitter
    uint16 constant STAKING_BPS = 5000;
    uint16 constant OPS_BPS     = 2000;
    // reserve gets the remainder (3000 bps)
    uint256 constant MIN_DISTRIBUTE = 100e6; // 100 USDG minimum sweep

    // Reserve params
    uint64 constant RESERVE_DELAY = 2 days;
    uint64 constant RESERVE_GRACE = 7 days;
    uint16 constant RESERVE_MAX_BPS = 1000; // 10% per action

    // Staking
    uint256 constant STAKING_REWARDS_DURATION = 7 days;

    // LP manager
    // How long emergencyRemoveLiquidity() stays available. After this it is
    // permanently dead, whether or not lockUntil was ever called — which is
    // what bounds the rug-pull window to something a buyer can verify on
    // chain. Long enough to deploy, verify and actually test the protocol;
    // short enough that it is not an open-ended promise. Override with
    // LP_EMERGENCY_HOURS.
    uint64 LP_EMERGENCY_WINDOW;
    address LP_RECOVERY_RECEIVER;

    // Junior supply. 1B RWAX so the launch pool can absorb appreciation
    // without hitting cosmetic whole-token barriers.
    uint256 constant INITIAL_RWAX_SUPPLY = 1_000_000_000e18;

    // ---- Deployed ----------------------------------------------------------
    struct Periphery {
        address reserve;
        address splitter;
        address staking;
        address lp;
        address issuer;
        address rwaxZapper;
        address usdrZapper;
        address twapProvider;
    }

    /// @dev Mirrors what ProtocolFactory.Deployment used to carry.
    struct Core {
        address rwax;
        address treasury;
        address usdr;
        address sUSDR;
        address navOracle;
        address buffer;
        address yieldAdapter;
        address stockBasketAdapter;
        address yieldDistributor;
        address pegController;
        address juniorATM;
    }

    /// @notice Deploy and wire the core protocol, in the order the factory used.
    /// @param  tempGovernor Holds `rwax.governor()` for the duration of this
    ///         function so the privileged wiring below can run; governance is
    ///         handed to GOVERNOR before it returns.
    function _deployCore(address tempGovernor) internal returns (Core memory d) {
        // 1. RWAX, with the deployer as interim governor.
        RWAX rwaxC = new RWAX("RWA Junior", "RWAX", tempGovernor, GUARDIAN);
        d.rwax = address(rwaxC);

        // 2. Core modules.
        d.treasury = address(new Treasury(d.rwax, USDG, PERF_FEE_RECEIVER));
        USDR usdrC = new USDR("RWA Dollar", "USDR", d.rwax, USDG);
        d.usdr = address(usdrC);
        d.sUSDR = address(new sUSDR(
            "Staked USDR", "sUSDR", d.rwax, IERC20(d.usdr), SUSDR_COOLDOWN, SUSDR_VESTING
        ));

        // 3. Support.
        d.navOracle = address(new NAVOracle(d.rwax, USDG_USD_FEED));
        d.buffer    = address(new Buffer(d.rwax, USDG, BUFFER_TARGET_MONTHS));

        // The senior yield venue is optional in code but expected in practice:
        // without it the senior tranche earns nothing but basket drift.
        if (YIELD_VAULT != address(0)) {
            d.yieldAdapter = address(new ERC4626Adapter(
                d.rwax, YIELD_VAULT, USDG, "spark-savings-usdg"
            ));
        }
        d.stockBasketAdapter = address(new StockBasketAdapter(
            d.rwax, USDG, UNISWAP_V3_ROUTER, "rwax-basket-v1"
        ));

        // 4. Engine.
        d.yieldDistributor = address(new YieldDistributor(d.rwax, USDG));
        d.pegController    = address(new PegController(d.rwax, PEG_EPOCH_LENGTH, INITIAL_DIVIDEND_BPS));
        d.juniorATM        = address(new JuniorATM(
            d.rwax, USDG, UNISWAP_V3_ROUTER, ATM_EPOCH_LENGTH, ATM_EPOCH_ISSUE_CAP
        ));

        // 5. Register all 8 required modules.
        rwaxC.registerModule(rwaxC.TREASURY(),          d.treasury);
        rwaxC.registerModule(rwaxC.USDR(),              d.usdr);
        rwaxC.registerModule(rwaxC.SUSDR(),             d.sUSDR);
        rwaxC.registerModule(rwaxC.YIELD_DISTRIBUTOR(), d.yieldDistributor);
        rwaxC.registerModule(rwaxC.PEG_CONTROLLER(),    d.pegController);
        rwaxC.registerModule(rwaxC.JUNIOR_ATM(),        d.juniorATM);
        rwaxC.registerModule(rwaxC.NAV_ORACLE(),        d.navOracle);
        rwaxC.registerModule(rwaxC.BUFFER(),            d.buffer);

        // 6. YieldDistributor must be able to mint par USDR.
        usdrC.setWhitelist(d.yieldDistributor, true);

        // 7. Bind the basket into the oracle, so the market-hours breaker works.
        NAVOracle(d.navOracle).setStockBasketAdapter(d.stockBasketAdapter);

        // 8. Attach adapters at weight 0; the governor rebalances into them later.
        if (d.yieldAdapter != address(0)) Treasury(d.treasury).addAdapter(d.yieldAdapter, 0);
        Treasury(d.treasury).addAdapter(d.stockBasketAdapter, 0);

        // 9. Seed the initial RWAX supply to the governor.
        address[] memory holders = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        holders[0] = GOVERNOR;
        amounts[0] = INITIAL_RWAX_SUPPLY;
        rwaxC.seedInitialSupply(holders, amounts);

        // 10. Freeze the module registry.
        rwaxC.finalize();
    }

    function run() external {
        _readEnv();

        address deployer = msg.sender;
        console2.log("deployer:", deployer);
        console2.log("governor:", GOVERNOR);

        vm.startBroadcast();

        // ---- 1. StrategicReserve (needed as feeReceiver + perfFeeReceiver) --
        StrategicReserve reserve = new StrategicReserve(
            GOVERNOR, RESERVE_DELAY, RESERVE_GRACE, RESERVE_MAX_BPS
        );
        console2.log("StrategicReserve:", address(reserve));

        // If deployer didn't set PERF_FEE_RECEIVER, default it to the reserve.
        if (PERF_FEE_RECEIVER == address(0)) PERF_FEE_RECEIVER = address(reserve);

        // ---- 2. Core protocol ----------------------------------------------
        // Deployed directly by this script rather than through a factory.
        //
        // ProtocolFactory compiled to a 112,269-byte runtime, and Robinhood
        // Chain enforces the standard EIP-170 limit — `eth_estimateGas` on its
        // deployment returns "max code size exceeded" against the live chain,
        // and the largest contracts already deployed there are ~24.5KB. A
        // repository comment claiming a 96KB cap was simply wrong. The factory
        // would have failed on the very first broadcast of the launch.
        //
        // Deploying from the script is also strictly better: each contract is
        // its own transaction (so a failure is recoverable rather than losing
        // the whole batch), and one contract leaves the trust surface entirely.
        // The deployer holds governor briefly, exactly as the factory did, and
        // hands it over at the end of this function.
        Core memory d = _deployCore(deployer);

        console2.log("RWAX:",              d.rwax);
        console2.log("USDR:",              d.usdr);
        console2.log("sUSDR:",             d.sUSDR);
        console2.log("Treasury:",          d.treasury);
        console2.log("NAVOracle:",         d.navOracle);
        console2.log("Buffer:",            d.buffer);
        console2.log("ERC4626Adapter:",    d.yieldAdapter);
        console2.log("StockBasketAdapter:",d.stockBasketAdapter);
        console2.log("YieldDistributor:",  d.yieldDistributor);
        console2.log("PegController:",     d.pegController);
        console2.log("JuniorATM:",         d.juniorATM);

        Periphery memory x;
        x.reserve = address(reserve);

        // ---- 3. Staking (must exist before FeeSplitter checks it) ----------
        RWAXStaking staking = new RWAXStaking(
            IERC20(d.rwax), IERC20(USDG), GOVERNOR, GOVERNOR, STAKING_REWARDS_DURATION
        );
        x.staking = address(staking);
        console2.log("RWAXStaking:", x.staking);

        // ---- 4. FeeSplitter ------------------------------------------------
        FeeSplitter splitter = new FeeSplitter(
            IERC20(USDG),
            IERC20(d.rwax),
            x.staking,
            OPS_RECEIVER,
            x.reserve,
            STAKING_BPS,
            OPS_BPS,
            MIN_DISTRIBUTE
        );
        x.splitter = address(splitter);
        console2.log("FeeSplitter:", x.splitter);

        // ---- 5. LiquidityManager (RWAX/WETH) -------------------------------
        // WETH, not USDG, is the launch counterparty. Measured on chain, WETH is
        // the counterparty on ~49% of this chain's Uniswap V2 pairs and USDG on
        // 0.6% — a RWAX/USDG pool would be a pool nobody could trade into.
        // Users arrive holding ETH, so ETH is the side that must be one hop.
        //
        // The cost of this choice is that RWAX no longer prices directly in the
        // accounting unit; the TWAP provider composes RWAX/WETH with WETH/USDG
        // instead (see UniswapV3TwapProvider.setRouteVia), and JuniorATM sells
        // through a two-hop path (see Configure.s.sol).
        (address t0, address t1) = d.rwax < WETH ? (d.rwax, WETH) : (WETH, d.rwax);
        LiquidityManager lp = new LiquidityManager(
            INonfungiblePositionManager(UNISWAP_V3_NPM),
            IERC20(t0),
            IERC20(t1),
            LP_FEE_TIER,
            GOVERNOR,
            GUARDIAN,
            // recoveryReceiver — IMMUTABLE. Where emergencyRemoveLiquidity()
            // sends the withdrawn position, and it can never be changed after
            // this transaction.
            //
            // This was the StrategicReserve, which made the emergency exit
            // useless for its actual purpose: the reserve is a 2-day timelock
            // with a 10%-per-action cap that only pays out to contracts, so
            // pulling liquidity mid-incident would have parked the funds
            // somewhere the operator could not reach for days.
            //
            // It is the governor's wallet instead: the whole point of the
            // primitive is to get the money out fast, in one transaction.
            LP_RECOVERY_RECEIVER,
            x.splitter,  // feeReceiver — routes LP fees into the splitter
            uint64(block.timestamp) + LP_EMERGENCY_WINDOW
        );
        x.lp = address(lp);
        console2.log("LiquidityManager:", x.lp);

        // ---- 6. Issuer + Zappers -------------------------------------------
        Issuer issuer = new Issuer(IERC20(USDG), IUSDR(d.usdr), IsUSDR(d.sUSDR), GOVERNOR);
        x.issuer = address(issuer);
        console2.log("Issuer:", x.issuer);

        RWAXZapper rwaxZapper = new RWAXZapper(
            IERC20(USDG),
            IERC20(d.rwax),
            IWETH9(payable(WETH)),
            IUniswapV3Router(UNISWAP_V3_ROUTER),
            IRWAXStakingMin(x.staking),
            LP_FEE_TIER, // must match the RWAX/WETH launch pool tier
            GOVERNOR
        );
        x.rwaxZapper = address(rwaxZapper);
        console2.log("RWAXZapper:", x.rwaxZapper);

        USDRZapper usdrZapper = new USDRZapper(
            USDG, d.usdr, d.sUSDR, WETH, UNISWAP_V3_ROUTER, GOVERNOR
        );
        x.usdrZapper = address(usdrZapper);
        console2.log("USDRZapper:", x.usdrZapper);

        // ---- 7. TWAP price provider ----------------------------------------
        // Not yet attached to the NAVOracle: it has no route until the RWAX
        // pool exists. Configure.s.sol points it at the pool and registers it.
        UniswapV3TwapProvider twap = new UniswapV3TwapProvider(d.rwax, USDG, USDG_USD_FEED);
        x.twapProvider = address(twap);
        console2.log("UniswapV3TwapProvider:", x.twapProvider);

        // ---- 8. Wiring that MUST happen or the protocol is dead on arrival --
        // Both of these need governor rights. When the deployer is governor
        // (the day-1 setup), do them now so the deployment is usable in one
        // transaction batch. Otherwise print them for the multisig to execute.
        if (deployer == GOVERNOR) {
            // USDR.mint() is whitelist-gated. Without this, every user-facing
            // senior entry point reverts NotWhitelisted.
            IUSDRAdmin(d.usdr).setWhitelist(x.issuer, true);
            IUSDRAdmin(d.usdr).setWhitelist(x.usdrZapper, true);
            console2.log("USDR whitelist granted: Issuer, USDRZapper");

            // FeeSplitter calls staking.notifyRewardAmount(), which is gated on
            // `distributor`. Left at GOVERNOR, distribute() reverts forever.
            staking.setDistributor(x.splitter);
            console2.log("RWAXStaking.distributor -> FeeSplitter");
        } else {
            console2.log("!! deployer != governor. Governor MUST execute:");
            console2.log("   USDR.setWhitelist(issuer, true)");
            console2.log("   USDR.setWhitelist(usdrZapper, true)");
            console2.log("   RWAXStaking.setDistributor(feeSplitter)");
        }

        // Governance moves last, once every privileged wiring above has run.
        if (GOVERNOR != deployer) {
            RWAX(d.rwax).setGovernor(GOVERNOR);
            console2.log("governor handed to:", GOVERNOR);
        }

        vm.stopBroadcast();

        _writeDeployment(d, x);
    }

    // ---- helpers -----------------------------------------------------------

    function _readEnv() internal {
        USDG              = vm.envAddress("USDG_ADDRESS");
        WETH              = vm.envAddress("WETH_ADDRESS");
        USDG_USD_FEED     = vm.envAddress("USDG_USD_FEED");
        UNISWAP_V3_ROUTER = vm.envAddress("UNISWAP_V3_ROUTER");
        UNISWAP_V3_NPM    = vm.envAddress("UNISWAP_V3_NPM");
        YIELD_VAULT = vm.envOr("YIELD_VAULT_ADDRESS", address(0));
        LP_FEE_TIER = uint24(vm.envOr("LP_FEE_TIER", uint256(3000)));
        LP_EMERGENCY_WINDOW = uint64(vm.envOr("LP_EMERGENCY_HOURS", uint256(72))) * 1 hours;
        require(LP_EMERGENCY_WINDOW <= 7 days, "emergency window must be <= 7 days");

        GOVERNOR          = vm.envAddress("GOVERNOR_ADDRESS");
        GUARDIAN          = vm.envAddress("GUARDIAN_ADDRESS");

        // Must be read AFTER GOVERNOR: it defaults to it. Reading it earlier
        // silently defaulted to address(0), which is an immutable, unfixable
        // destination for the emergency withdrawal.
        LP_RECOVERY_RECEIVER = vm.envOr("LP_RECOVERY_RECEIVER", GOVERNOR);
        PERF_FEE_RECEIVER = vm.envOr("PERF_FEE_RECEIVER", address(0));
        OPS_RECEIVER      = vm.envAddress("OPS_RECEIVER");

        require(USDG != address(0),              "USDG_ADDRESS unset");
        require(WETH != address(0),              "WETH_ADDRESS unset");
        require(USDG_USD_FEED != address(0),     "USDG_USD_FEED unset");
        require(UNISWAP_V3_ROUTER != address(0), "UNISWAP_V3_ROUTER unset");
        require(UNISWAP_V3_NPM != address(0),    "UNISWAP_V3_NPM unset");
        require(GOVERNOR != address(0),          "GOVERNOR_ADDRESS unset");
        require(GUARDIAN != address(0),          "GUARDIAN_ADDRESS unset");
        require(LP_RECOVERY_RECEIVER != address(0), "LP_RECOVERY_RECEIVER resolved to zero");
        require(OPS_RECEIVER != address(0),      "OPS_RECEIVER unset");
    }

    function _writeDeployment(Core memory d, Periphery memory x) internal {
        string memory obj = "deployment";
        vm.serializeUint(obj, "chainId", block.chainid);
        vm.serializeAddress(obj, "usdg", USDG);
        vm.serializeAddress(obj, "weth", WETH);
        vm.serializeAddress(obj, "rwax", d.rwax);
        vm.serializeAddress(obj, "usdr", d.usdr);
        vm.serializeAddress(obj, "sUSDR", d.sUSDR);
        vm.serializeAddress(obj, "treasury", d.treasury);
        vm.serializeAddress(obj, "navOracle", d.navOracle);
        vm.serializeAddress(obj, "buffer", d.buffer);
        vm.serializeAddress(obj, "yieldAdapter", d.yieldAdapter);
        vm.serializeAddress(obj, "stockBasketAdapter", d.stockBasketAdapter);
        vm.serializeAddress(obj, "yieldDistributor", d.yieldDistributor);
        vm.serializeAddress(obj, "pegController", d.pegController);
        vm.serializeAddress(obj, "juniorATM", d.juniorATM);
        vm.serializeAddress(obj, "strategicReserve", x.reserve);
        vm.serializeAddress(obj, "feeSplitter", x.splitter);
        vm.serializeAddress(obj, "staking", x.staking);
        vm.serializeAddress(obj, "liquidityManager", x.lp);
        vm.serializeAddress(obj, "issuer", x.issuer);
        vm.serializeAddress(obj, "zapper", x.rwaxZapper);
        vm.serializeAddress(obj, "usdrZapper", x.usdrZapper);
        string memory out = vm.serializeAddress(obj, "twapProvider", x.twapProvider);

        string memory path = string.concat("deployments/", vm.toString(block.chainid), ".json");
        vm.writeFile(path, out);
        console2.log("Deployment written to:", path);
    }
}
