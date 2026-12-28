#!/usr/bin/env node
/**
 * check-web-abi.js — assert every function the website calls actually exists.
 *
 * The public site (rwa-protocol-WEB) has no build step and no dependencies, so
 * it encodes calls from hand-written signature strings rather than from a
 * generated ABI. That is fine right up until a signature is wrong, at which
 * point there is no compile error and no test failure — just an unexplained
 * revert the first time a user clicks the button.
 *
 * This happened: the site called `getReward()` on RWAXStaking, which names that
 * function `claim()`. Nothing caught it until the flow was run end to end.
 *
 * So: extract every signature the site encodes, and require each one to exist
 * either on one of our compiled contracts or in the small allowlist of external
 * interfaces (ERC-20, WETH9, Uniswap). Exits non-zero on the first unknown.
 *
 *   node script/check-web-abi.js [--web <path to rwa-protocol-WEB>]
 */
"use strict";

const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");

const args = process.argv.slice(2);
const webIdx = args.indexOf("--web");
const webDir = webIdx >= 0
  ? args[webIdx + 1]
  : path.join(__dirname, "..", "..", "rwa-protocol-WEB");

const protocolJs = path.join(webDir, "protocol.js");
if (!fs.existsSync(protocolJs)) {
  console.log(`check-web-abi: ${protocolJs} not found — skipping (clone the web repo beside this one to enable)`);
  process.exit(0);
}

// Signatures that belong to contracts we do not compile here.
const EXTERNAL = new Set([
  // ERC-20
  "balanceOf(address)", "allowance(address,address)", "approve(address,uint256)",
  "totalSupply()", "decimals()", "transfer(address,uint256)",
  // WETH9
  "deposit()", "withdraw(uint256)",
  // Uniswap
  "quoteExactInputSingle((address,address,uint256,uint24,uint160))",
  "exactInputSingle((address,address,uint24,address,uint256,uint256,uint160))",
  "exactInput((bytes,address,uint256,uint256))",
  // Multicall3
  "aggregate3((address,bool,bytes)[])",
  // ERC-4626 (sUSDR inherits these from OpenZeppelin; kept here because the
  // allowlist below is built from our own sources only)
  "asset()", "totalAssets()", "convertToAssets(uint256)", "convertToShares(uint256)",
  "maxDeposit(address)", "maxWithdraw(address)", "redeem(uint256,address,address)",
  "deposit(uint256,address)"
]);

// Pull `encodeCall("sig", ...)`, `selector("sig")` and `SEL` table entries.
const src = fs.readFileSync(protocolJs, "utf8");
const found = new Set();
for (const re of [
  /encodeCall\(\s*"([^"]+)"/g,
  /selector\(\s*"([^"]+)"/g,
  /:\s*"([A-Za-z_][A-Za-z0-9_]*\([^"]*\))"/g   // SEL: { name: "sig(...)" }
]) {
  let m;
  while ((m = re.exec(src)) !== null) found.add(m[1]);
}

if (found.size === 0) {
  console.error("check-web-abi: parsed no signatures out of protocol.js — the extractor is broken");
  process.exit(1);
}

// Every function on every contract we compile.
const OURS = [
  "RWAX", "USDR", "sUSDR", "Treasury", "NAVOracle", "Buffer", "PegController",
  "JuniorATM", "YieldDistributor", "StockBasketAdapter", "ERC4626Adapter",
  "RWAXStaking", "Issuer", "RWAXZapper", "USDRZapper", "FeeSplitter",
  "LiquidityManager", "StrategicReserve", "UniswapV3TwapProvider"
];

const known = new Set(EXTERNAL);
const owners = new Map();
for (const c of OURS) {
  let out;
  try {
    out = execFileSync("forge", ["inspect", c, "methodIdentifiers"], {
      cwd: path.join(__dirname, ".."), encoding: "utf8", stdio: ["ignore", "pipe", "ignore"]
    });
  } catch {
    console.error(`check-web-abi: could not inspect ${c} — run \`forge build\` first`);
    process.exit(1);
  }
  for (const line of out.split("\n")) {
    const m = /^\|\s*([^|\s]+\([^)]*\))\s*\|/.exec(line.trim());
    if (m) {
      known.add(m[1]);
      if (!owners.has(m[1])) owners.set(m[1], c);
    }
  }
}

const missing = [...found].filter((s) => !known.has(s)).sort();

console.log(`check-web-abi: ${found.size} signatures used by the site, ${known.size} known`);
if (missing.length) {
  console.error("\ncheck-web-abi: the site calls functions that do not exist:\n");
  for (const s of missing) console.error(`  ✗ ${s}`);
  console.error("\nFix protocol.js (or the contract). A wrong signature is a silent revert at click time.\n");
  process.exit(1);
}
console.log("check-web-abi: every signature the site calls exists on a real contract ✓");
