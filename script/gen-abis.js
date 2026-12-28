#!/usr/bin/env node
/**
 * gen-abis.js — extract the ABIs the frontend needs out of forge's build output.
 *
 *     forge build && node script/gen-abis.js
 *
 * Writes web/lib/abis.ts.
 *
 * WHY GENERATE RATHER THAN HAND-WRITE: a hand-maintained ABI drifts silently.
 * The frontend keeps calling `premiumBps()` long after the contract renamed it
 * to `rwaxPremiumBps()`, and nothing fails until a user clicks the button. By
 * reading `out/<Contract>.sol/<Contract>.json` the ABI is, by construction,
 * whatever was actually compiled.
 *
 * It also prunes to an explicit allowlist of members per contract, so the
 * bundle carries the ~60 functions the UI uses rather than all ~400, and so
 * that a member disappearing from a contract is a hard build error here rather
 * than a runtime revert in the browser.
 */

const fs = require("fs");
const path = require("path");

const ROOT = path.join(__dirname, "..");
const OUT_DIR = path.join(ROOT, "out");
const TARGET = path.join(ROOT, "web", "lib", "abis.ts");

/** contract -> the members the frontend actually touches. */
const WANTED = {
  RWAX: [
    "name", "symbol", "decimals", "totalSupply", "balanceOf", "allowance",
    "approve", "transfer", "governor", "guardian", "isFinalized",
    "treasury", "usdr", "sUSDR", "navOracle", "buffer", "juniorATM",
    "pegController", "yieldDistributor"
  ],
  USDR: [
    "name", "symbol", "decimals", "totalSupply", "balanceOf", "allowance",
    "approve", "transfer", "mintFeeBps", "redeemFeeBps", "mintCap",
    "quoteMint", "quoteRedeem", "redemptionValue", "isWhitelisted",
    "isDenylisted", "redeem"
  ],
  sUSDR: [
    "name", "symbol", "decimals", "totalSupply", "balanceOf", "allowance",
    "approve", "asset", "totalAssets", "convertToAssets", "convertToShares",
    "previewDeposit", "previewRedeem", "maxWithdraw", "maxRedeem",
    "deposit", "withdraw", "redeem", "cooldown", "claim", "ticket",
    "cooldownPeriod", "vestingPeriod", "strictMode", "unvested",
    "vestEnd", "reservedForTickets", "CooldownStarted"
  ],
  Treasury: [
    "totalCollateralValue", "totalSeniorLiabilities", "juniorNAV",
    "redemptionValue", "performanceFeeBps", "usdgDecimals", "adaptersLength",
    "adapters", "harvest"
  ],
  NAVOracle: [
    "usdgUsd", "rwaxUsd", "usdrUsd", "rwaxNAV", "rwaxPremiumBps",
    "usdrPegDeviationBps", "equityMarketOpen", "stockBasketValueUsd",
    "assertHealthy", "rwaxProvider", "usdrProvider", "usdgBandBps",
    "rvLowerBandBps"
  ],
  Buffer: ["balance", "monthsOfCoverX100", "targetMonths", "reserveAsset"],
  PegController: [
    "targetDividendBps", "dynamicCapBps", "epochLength", "lastPokeEpoch",
    "pokeEnabled", "atParMintOpen", "atParRedeemOpen", "redemptionPremiumBps",
    "expectedBaseYieldBps", "poke"
  ],
  JuniorATM: [
    "premiumThresholdBps", "subsidyShareBps", "epochIssueCap", "epochLength",
    "poolFee", "swapRouter", "mintedInEpoch", "execute"
  ],
  YieldDistributor: ["totalDistributed", "lastDropAt", "paidThisYearUsdg", "yearStart"],
  StockBasketAdapter: [
    "stockCount", "tokens", "configs", "totalValueUsd", "allFeedsOpen",
    "totalAssets", "isRegistered"
  ],
  RWAXStaking: [
    "name", "symbol", "decimals", "totalSupply", "balanceOf",
    "stakingToken", "rewardToken", "rewardsToken", "rewardRate",
    "rewardsDuration", "periodFinish", "earned", "lastTimeRewardApplicable",
    "getRewardForDuration", "stake", "unstake", "claim", "exit", "distributor"
  ],
  Issuer: [
    "usdg", "usdr", "susdr", "paused",
    "depositUSDG", "mintUSDR", "redeemUSDR", "quoteDeposit", "quoteRedeem"
  ],
  // The junior door. `buyWithETH`/`sellForETH` are the paths the UI leads with;
  // `buyWithToken` covers anyone already holding USDG.
  RWAXZapper: [
    "usdg", "rwax", "weth", "poolFee", "paused", "pathToRwax",
    "buyWithETH", "buyWithToken", "sellForETH"
  ],
  // The senior door, symmetric: in with ETH, out with ETH.
  USDRZapper: [
    "usdg", "usdr", "sUSDR", "weth", "swapPathToUsdg", "swapPathUsdgToWeth",
    "zapIn", "zapInETH", "zapOutToETH", "zapOutSharesToETH"
  ],
  FeeSplitter: [
    "feeAsset", "secondaryAsset", "stakingDest", "opsDest", "reserveDest",
    "stakingBps", "opsBps", "minDistribute", "previewDistribute", "distribute"
  ],
  LiquidityManager: [
    "tokenId", "lockedUntil", "isLocked", "positionLiquidity", "feeReceiver",
    "collectFees"
  ],
  StrategicReserve: [
    "governor", "EXECUTION_DELAY", "EXECUTION_GRACE", "MAX_PER_ACTION_BPS",
    "nextProposalId", "proposalState", "currentCap"
  ],
  UniswapV3TwapProvider: ["priceUsd", "priceInUsdg", "routes", "twapWindow"]
};

/** Standard ERC-20 surface, for USDG and the basket tokens. */
const ERC20 = [
  { name: "name", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "string" }] },
  { name: "symbol", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "string" }] },
  { name: "decimals", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "uint8" }] },
  { name: "totalSupply", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "uint256" }] },
  {
    name: "balanceOf", type: "function", stateMutability: "view",
    inputs: [{ name: "account", type: "address" }], outputs: [{ type: "uint256" }]
  },
  {
    name: "allowance", type: "function", stateMutability: "view",
    inputs: [{ name: "owner", type: "address" }, { name: "spender", type: "address" }],
    outputs: [{ type: "uint256" }]
  },
  {
    name: "approve", type: "function", stateMutability: "nonpayable",
    inputs: [{ name: "spender", type: "address" }, { name: "value", type: "uint256" }],
    outputs: [{ type: "bool" }]
  },
  {
    name: "transfer", type: "function", stateMutability: "nonpayable",
    inputs: [{ name: "to", type: "address" }, { name: "value", type: "uint256" }],
    outputs: [{ type: "bool" }]
  }
];

const AGGREGATOR_V3 = [
  { name: "decimals", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "uint8" }] },
  {
    name: "latestRoundData", type: "function", stateMutability: "view", inputs: [],
    outputs: [
      { name: "roundId", type: "uint80" },
      { name: "answer", type: "int256" },
      { name: "startedAt", type: "uint256" },
      { name: "updatedAt", type: "uint256" },
      { name: "answeredInRound", type: "uint80" }
    ]
  }
];

function loadArtifact(contract) {
  // forge writes out/<File>.sol/<Contract>.json; the file name usually matches
  // the contract but not always, so fall back to a scan.
  const direct = path.join(OUT_DIR, `${contract}.sol`, `${contract}.json`);
  if (fs.existsSync(direct)) return JSON.parse(fs.readFileSync(direct, "utf8"));

  for (const dir of fs.readdirSync(OUT_DIR)) {
    const p = path.join(OUT_DIR, dir, `${contract}.json`);
    if (fs.existsSync(p)) return JSON.parse(fs.readFileSync(p, "utf8"));
  }
  return null;
}

if (!fs.existsSync(OUT_DIR)) {
  console.error("out/ not found — run `forge build` first");
  process.exit(1);
}

const parts = [];
const problems = [];

for (const [contract, wanted] of Object.entries(WANTED)) {
  const art = loadArtifact(contract);
  if (!art) { problems.push(`${contract}: artifact not found`); continue; }

  const abi = art.abi.filter((m) => wanted.includes(m.name));
  const found = new Set(abi.map((m) => m.name));
  const missing = wanted.filter((w) => !found.has(w));
  if (missing.length) problems.push(`${contract}: missing ${missing.join(", ")}`);

  parts.push(
    `export const ${contract.replace(/^s/, "s")}Abi = ${JSON.stringify(abi, null, 2)} as const;`
  );
  console.log(`  ${contract.padEnd(24)} ${abi.length} members${missing.length ? `  (missing: ${missing.join(", ")})` : ""}`);
}

if (problems.length) {
  console.error("\nABI extraction problems:");
  for (const p of problems) console.error("  - " + p);
  console.error(
    "\nThis means the frontend allowlist in script/gen-abis.js references members\n" +
    "that no longer exist on the contract. Fix the allowlist (or the contract)\n" +
    "rather than shipping a UI that calls a function that is not there.\n"
  );
  process.exit(1);
}

const banner = `// GENERATED FILE — do not edit by hand.
//
// Produced by \`forge build && node script/gen-abis.js\`, which reads the
// compiled artifacts in out/ and keeps only the members the UI actually calls.
//
// Because these come from the compiler rather than being transcribed, the
// frontend cannot drift from the contracts: if a function is renamed or
// removed, gen-abis.js fails the build instead of the browser failing at
// click time.
`;

const ts = `${banner}
export const erc20Abi = ${JSON.stringify(ERC20, null, 2)} as const;

export const aggregatorV3Abi = ${JSON.stringify(AGGREGATOR_V3, null, 2)} as const;

${parts.join("\n\n")}
`;

fs.mkdirSync(path.dirname(TARGET), { recursive: true });
fs.writeFileSync(TARGET, ts);
console.log(`\nwrote ${path.relative(ROOT, TARGET)}  (${(ts.length / 1024).toFixed(1)} KB)`);
