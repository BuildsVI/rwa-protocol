// addresses.js
//
// Canonical external-contract addresses on Robinhood Chain (Arbitrum Orbit L2).
//
// ─────────────────────────────────────────────────────────────────────────────
// PROVENANCE — every mainnet address below was read from chain, not from a
// blog post. Verified 2026-08-07 against https://rpc.mainnet.chain.robinhood.com
// (chain id 0x1237 = 4663) with `script/verify-addresses.sh`:
//
//   • Tokens        — `symbol()` / `decimals()` match the label.
//   • Uniswap V3    — NPM.factory() == SwapRouter02.factory() == QuoterV2.factory()
//                     == the factory listed here; NPM.WETH9() == WETH here.
//                     Cross-checked against Uniswap/contracts deployments/4663.md.
//   • Chainlink     — `latestRoundData()` returns a live, sane price and a
//                     recent `updatedAt`; `decimals()` == 8. Sourced from
//                     Chainlink's reference-data-directory feed manifest for
//                     `robinhood-mainnet`.
//   • Stock tokens  — the CANONICAL Robinhood-issued ERC-20s (name suffix
//                     "• Robinhood Token"). Beware: the chain is full of
//                     copycat tokens with identical symbols (there are 4
//                     different "MSTR"s). Only these addresses are real.
//
// Re-run `npm run verify:addresses` before any deploy. Do NOT hand-edit.
// ─────────────────────────────────────────────────────────────────────────────
//
// NOTE ON THIS FILE:
//   These are the addresses THIS PROTOCOL DEPENDS ON — not addresses of
//   contracts we deploy. Deploy outputs are written to deployments/<chainId>.json
//   by script/Deploy.s.sol and mirrored into web/lib/addresses.ts.
//
//   Do NOT commit real deployer keys in this repo.

/**
 * @typedef {Object} ChainConfig
 * @property {number} chainId
 * @property {string} name
 * @property {string} rpcUrl
 * @property {string} explorer
 * @property {Object} tokens
 * @property {Object} chainlink
 * @property {Object} uniswap
 * @property {Object} yieldVenues
 * @property {Object} stocks
 * @property {Object} pools
 */

/** @type {ChainConfig} */
const mainnet = {
  chainId: 4663,
  name: "Robinhood Chain",
  rpcUrl: "https://rpc.mainnet.chain.robinhood.com",
  explorer: "https://robinhoodchain.blockscout.com",
  explorerApi: "https://robinhoodchain.blockscout.com/api",

  // ---- Base tokens -------------------------------------------------------
  tokens: {
    // Global Dollar (Paxos). 6 decimals. ~$338M supply, ~50k holders.
    USDG: "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
    // Canonical WETH9. 18 decimals.
    WETH: "0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73",
    // Ethena USDe — present on chain, not used by the protocol. Informational.
    USDE: "0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34"
  },

  // ---- Chainlink data feeds ---------------------------------------------
  //   AggregatorV3Interface, all 8 decimals, 86400s heartbeat + deviation
  //   triggers. Equity feeds publish 24/5 following US market hours; the
  //   StockBasketAdapter uses that cadence as its market-open proxy.
  chainlink: {
    // 24/7 crypto + stablecoin feeds
    USDG_USD: "0x61B7e5650328764B076A108EFF5fa7282a1B9aD2",
    USDC_USD: "0x9e6f4605992a899eE2999999F3Ec80C41F452546",
    USDT_USD: "0xbf3550B6fAe1671da7C238Af12e03Ac586BEf3B1",
    ETH_USD:  "0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9",

    // 24/5 equity + ETF feeds ("Robinhood <TICKER> / USD")
    AAPL_USD:  "0x6B22A786bAa607d76728168703a39Ea9C99f2cD0",
    TSLA_USD:  "0x4A1166a659A55625345e9515b32adECea5547C38",
    NVDA_USD:  "0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15",
    MSFT_USD:  "0x45C3C877C15E6BA2EBB19eA114Ea508d14C1Af2E",
    GOOGL_USD: "0xF6f373a037c30F0e5010d854385cA89185AE638b",
    SPY_USD:   "0x319724394D3A0e3669269846abE664Cd621f9f6A",
    QQQ_USD:   "0x80901d846d5D7B030F26B480776EE3b29374C2ae",
    SLV_USD:   "0x209b73908e92Ae021826eD79609845451Ecba2ce",
    SGOV_USD:  "0xa0DF4ee0fFf975306345875E3548Fcc519577A11",

    // Additional equity feeds available if governance extends the basket.
    META_USD: "0x7C38C00C30BEe9378381E7B6135d7283356D71b1",
    AMZN_USD: "0xD5a1508ceD74c084eBf3cBe853e2C968fB2a651C",
    AMD_USD:  "0x943A29E7ae51A4798823ca9eEd2ed533B2A22C72",
    COIN_USD: "0xA3a468A452940B7D6b69991207B508c609a98Ef2",
    MSTR_USD: "0x396118bdFB181e6240E74D243F266B061c0edc3D",
    GME_USD:  "0x27C71df6A64fB476468EdF256CF72c038baB5B67"
  },

  // ---- Uniswap V3 (canonical deployment on RH Chain) --------------------
  //   From Uniswap/contracts deployments/4663.md, cross-verified on-chain.
  //
  //   ⚠ `router` is SwapRouter02, whose exactInput* structs have NO
  //   `deadline` field. src/interfaces/external/IUniswapV3Router.sol matches
  //   this shape. Using the v1 SwapRouter ABI produces a different function
  //   selector and every swap reverts. See the note in that file.
  uniswap: {
    factory:         "0x1F7d7550B1b028f7571E69A784071F0205FD2EfA",
    router:          "0xCaf681a66D020601342297493863E78C959E5cb2", // SwapRouter02
    quoter:          "0x33e885ed0EC9BF04eCFb19341582AADCB4C8a9e7", // QuoterV2
    positionManager: "0x73991a25C818Bf1f1128dEAaB1492D45638DE0D3", // NonfungiblePositionManager
    tickLens:        "0x7DfD4F31bE6814D2906bDe155c3E1B146EAc1468",
    multicall:       "0x282A3c4D320CC7f0d5EAF56b8029E4B88338F0a3",
    universalRouter: "0x8876789976DECbFCbbbE364623c63652dB8c0904",
    permit2:         "0x000000000022D473030F116dDEE9F6B43aC78BA3",
    v2Factory:       "0x8BceAA40B9AcDFAEDF85adF4Ff01f5aD6517937F",
    v2Router:        "0x89E5DB8b5aa49aA85AC63F691524311AEB649EBa"
  },

  // ---- Senior yield venue (ERC-4626 over USDG) --------------------------
  //   Where the senior tranche's yield actually comes from. The adapter
  //   (src/support/adapters/ERC4626Adapter.sol) is venue-agnostic: anything
  //   here only has to be a real ERC-4626 whose asset() is USDG.
  //
  //   `sparkSavingsUSDG` is verified live and is the launch default. Morpho
  //   Blue IS deployed on this chain (it is the single largest USDG holder,
  //   ~44M) but exposes no MetaMorpho ERC-4626 vault that Morpho's own API
  //   indexes for chain 4663, so we do not point the adapter at it.
  //
  //   ⚠ syrupUSDG is NOT a vault here. name()/symbol()/totalSupply() answer,
  //   but asset(), totalAssets() and convertToAssets() all revert — it is a
  //   plain ERC-20 representation. An earlier revision of the audit notes
  //   called it "a genuine ERC-4626 over USDG"; that was wrong.
  yieldVenues: {
    // Spark Savings USDG. 6 decimals. ~36.4M USDG, ~463M deposit capacity.
    sparkSavingsUSDG: "0xde770c84FE66E063336b31737cFE9790f18c4087",
    // Morpho Blue singleton — reference only, not an ERC-4626.
    morphoBlue:       "0x9D53d5E3bd5E8d4Cbfa6DB1ca238AEA02E651010",
    // NOT a vault on this chain. Recorded so nobody rediscovers it as one.
    syrupUSDG_NOT_4626: "0x40858070814a57FdF33a613ae84fE0a8b4a874f7"
  },

  // ---- Tokenized equities on Robinhood Chain ----------------------------
  //   The CURATED basket. These are the official Robinhood-issued tokens
  //   ("<Company> • Robinhood Token"), all 18 decimals, each with a live
  //   Chainlink feed AND a live Uniswap V3 pool against USDG.
  stocks: {
    AAPL:  "0xaF3D76f1834A1d425780943C99Ea8A608f8a93f9",
    TSLA:  "0x322F0929c4625eD5bAd873c95208D54E1c003b2d",
    NVDA:  "0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC",
    MSFT:  "0xe93237C50D904957Cf27E7B1133b510C669c2e74",
    GOOGL: "0x2e0847E8910a9732eB3fb1bb4b70a580ADAD4FE3",
    SPY:   "0x117cc2133c37B721F49dE2A7a74833232B3B4C0C",
    QQQ:   "0xD5f3879160bc7c32ebb4dC785F8a4F505888de68",
    SLV:   "0x411eFb0E7f985935DAec3D4C3ebaEa0d0AD7D89f",
    SGOV:  "0x92FD66527192E3e61d4DDd13322Aa222DE86F9B5"
  },

  // ---- Existing <STOCK>/USDG Uniswap V3 pools ---------------------------
  //   IMPORTANT: the protocol does NOT need to bootstrap stock liquidity —
  //   these pools already exist with real depth. `feeTier` is the deepest
  //   live pool per pair as measured on 2026-08-07; `usdgDepth` is the USDG
  //   side of the pool at that time (6-dec units, for sizing rebalances).
  //
  //   StockBasketAdapter swap paths are built from these fee tiers by
  //   `script/ConfigureBasket.s.sol`. Re-measure before large rebalances:
  //   MSFT and GOOGL are thin and will take real slippage above ~$5k.
  pools: {
    //   Deepest live venue per basket leg, re-measured across ALL FOUR fee
    //   tiers on 2026-08-30 (the earlier pass fixed a tier per pair and so
    //   recorded some shallow ones). `usdgDepth` is the USDG side, 6-dec.
    //
    //   Corrections against the previous revision — these were real execution
    //   losses waiting to happen:
    //     SPY   was @3000 (14k)   -> @500  (43k), and deeper still via WETH
    //     GOOGL was @3000 (8k)    -> @500  (46k)
    //     SLV   was @10000 (7.5k) -> @3000 (68k)
    //
    //   StockBasketAdapter paths are built from these by Configure.s.sol.
    //   SGOV is genuinely thin — keep its rebalances small. Re-measure before
    //   any large rebalance; these move week to week.
    SPY:   { feeTier: 500,   pool: "0xa7Bb1AC63BBaB0C44316E6c8C455213441689167", usdgDepth: "43138218158" },
    QQQ:   { feeTier: 3000,  pool: "0xEbD78dcfc8a6b3A696f1E191aD1ff321f9579f79", usdgDepth: "26108788872" },
    AAPL:  { feeTier: 3000,  pool: "0x783C9bbB765047CFdD2b84b92b2Ca9F11D34b7Ed", usdgDepth: "100784954219" },
    NVDA:  { feeTier: 500,   pool: "0xd4EB21209C4D6093f80B5b84f5C45cc093EA14a3", usdgDepth: "3110669577118" },
    MSFT:  { feeTier: 3000,  pool: "0xeb60bCD1D920ad6E102690CCFC6fB488899E1510", usdgDepth: "99175945892" },
    GOOGL: { feeTier: 500,   pool: "0x34D0dC122CF9A8Eb296fC5e0D3A233625D7d19b7", usdgDepth: "46411501841" },
    TSLA:  { feeTier: 3000,  pool: "0xf4ACdAEEB7022862A763C9B1B885e11191c889E3", usdgDepth: "88305547078" },
    SLV:   { feeTier: 3000,  pool: "0x8cB787e6c315D464775289BaD00FDD67d53Ecb3D", usdgDepth: "68593099945" },
    SGOV:  { feeTier: 3000,  pool: "0xfAb520051f96F4D2a32c22B6a3dD7fFfdf231bFe", usdgDepth: "7334577448" },
    // The ETH<->USDG bridge. Every native-ETH entry and exit crosses it, and it
    // is the second hop of the RWAX price route. ~1,224 WETH / ~4.04M USDG:
    // a 5 ETH swap through it costs 1 basis point, measured on a fork.
    WETH:  { feeTier: 100,   pool: "0x52e65B17fB6E5BA00Ed806f37Afcd2DaA50271Ca", usdgDepth: "4038251366544" }
  },

  //   SPY is the one basket leg whose deepest venue is against WETH rather
  //   than USDG ($259k vs $43k), so it routes USDG -> WETH -> SPY.
  wethPools: {
    SPY: { feeTier: 500, pool: "0xDDCBBa3666f578E3F09516f21Ff85BFee859AB5e", wethDepth: "108168950701464762691" }
  },

  // ---- Launch parameters -------------------------------------------------
  //   The RWAX launch pool. WETH is the counterparty, because WETH is what
  //   this chain trades against: measured across 5,620 sampled Uniswap V2
  //   pairs, WETH is one side of 49.4% and USDG of 0.6%.
  //
  //   `bridgePool` is how the protocol gets back to its accounting unit — the
  //   second hop of the RWAX price route, and the ETH<->USDG leg of every zap.
  launch: {
    pairWith: "WETH",
    feeTier: 3000,
    // The bridge the protocol uses to get between ETH and its accounting unit,
    // and the second hop of the RWAX price route. Deepest WETH/USDG pool.
    bridgePool: "0x52e65B17fB6E5BA00Ed806f37Afcd2DaA50271Ca",
    bridgeFeeTier: 100
  }
};

/** @type {ChainConfig} */
const testnet = {
  chainId: 46630,
  name: "Robinhood Chain Testnet",
  rpcUrl: "https://rpc.testnet.chain.robinhood.com/rpc",
  explorer: "https://explorer.testnet.chain.robinhood.com",
  explorerApi: "https://explorer.testnet.chain.robinhood.com/api",

  // Testnet equivalents are NOT published as a canonical list. Deploy mocks
  // with `script/DeployTestnetMocks.s.sol`, which writes the addresses it
  // creates into deployments/46630.mocks.json and can be merged in here.
  // Everything below stays zero until that runs — a zero address makes
  // Deploy.s.sol fail fast rather than deploy against nothing.
  tokens:    { USDG: ZERO(), WETH: ZERO(), USDE: ZERO() },
  chainlink: {
    USDG_USD: ZERO(), USDC_USD: ZERO(), USDT_USD: ZERO(), ETH_USD: ZERO(),
    AAPL_USD: ZERO(), TSLA_USD: ZERO(), NVDA_USD: ZERO(), MSFT_USD: ZERO(),
    GOOGL_USD: ZERO(), SPY_USD: ZERO(), QQQ_USD: ZERO(), SLV_USD: ZERO(),
    SGOV_USD: ZERO()
  },
  uniswap:   { factory: ZERO(), router: ZERO(), quoter: ZERO(), positionManager: ZERO() },
  yieldVenues: { sparkSavingsUSDG: ZERO(), morphoBlue: ZERO() },
  stocks:    {
    AAPL: ZERO(), TSLA: ZERO(), NVDA: ZERO(), MSFT: ZERO(), GOOGL: ZERO(),
    SPY: ZERO(), QQQ: ZERO(), SLV: ZERO(), SGOV: ZERO()
  },
  pools:     {},
  launch:    { pairWith: "WETH", feeTier: 3000, bridgePool: ZERO(), bridgeFeeTier: 100 }
};

function ZERO() { return "0x0000000000000000000000000000000000000000"; }

/** Basket display metadata — shared by the frontend and the config scripts. */
const BASKET = [
  { ticker: "SPY",   name: "S&P 500 ETF",     targetWeightBps: 2200 },
  { ticker: "QQQ",   name: "Nasdaq-100 ETF",  targetWeightBps: 1600 },
  { ticker: "AAPL",  name: "Apple",           targetWeightBps: 1200 },
  { ticker: "NVDA",  name: "NVIDIA",          targetWeightBps: 1200 },
  { ticker: "MSFT",  name: "Microsoft",       targetWeightBps: 1000 },
  { ticker: "GOOGL", name: "Alphabet",        targetWeightBps:  800 },
  { ticker: "TSLA",  name: "Tesla",           targetWeightBps:  800 },
  { ticker: "SLV",   name: "iShares Silver",  targetWeightBps:  600 },
  { ticker: "SGOV",  name: "0-3M T-Bill ETF", targetWeightBps:  600 }
];

const byChainId = { 4663: mainnet, 46630: testnet };

module.exports = { mainnet, testnet, byChainId, BASKET };
