#!/usr/bin/env node
/**
 * verify-addresses.js
 *
 * Reads every external address in `script/addresses.js` back off the chain and
 * asserts it is what the file claims. Run this before ANY deploy:
 *
 *     npm run verify:addresses            # mainnet (4663)
 *     CHAIN_ID=46630 npm run verify:addresses
 *
 * Exits non-zero on the first hard failure, so it can gate a deploy in CI or
 * in `script/launch.sh`.
 *
 * What it checks
 *   tokens     symbol() and decimals() match the label in the config
 *   uniswap    NPM / SwapRouter02 / QuoterV2 all point at the same factory,
 *              and NPM.WETH9() equals the WETH we configured
 *   router     the deployed bytecode contains the SwapRouter02 selectors and
 *              NOT the v1 SwapRouter ones — the ABI mismatch that silently
 *              breaks every protocol swap
 *   chainlink  decimals() == 8, latestRoundData() answer > 0, and updatedAt is
 *              recent enough to be plausible
 *   stocks     symbol() matches AND name() carries the "Robinhood" issuer
 *              marker, because the chain hosts copycat tokens with identical
 *              symbols at different addresses
 *   pools      factory.getPool(stock, USDG, feeTier) equals the cached pool
 *              address and the pool actually holds inventory
 */

const { byChainId } = require("./addresses.js");

const CHAIN_ID = Number(process.env.CHAIN_ID || 4663);
const cfg = byChainId[CHAIN_ID];
if (!cfg) {
  console.error(`Unknown CHAIN_ID ${CHAIN_ID}`);
  process.exit(1);
}
const RPC = process.env.RPC_URL || cfg.rpcUrl;
const ZERO = "0x0000000000000000000000000000000000000000";

let failures = 0;
let warnings = 0;
let checks = 0;

const C = {
  ok: (s) => `\x1b[32m${s}\x1b[0m`,
  bad: (s) => `\x1b[31m${s}\x1b[0m`,
  warn: (s) => `\x1b[33m${s}\x1b[0m`,
  dim: (s) => `\x1b[2m${s}\x1b[0m`
};

function pass(label, detail = "") {
  checks++;
  console.log(`  ${C.ok("PASS")}  ${label}${detail ? C.dim("  " + detail) : ""}`);
}
function fail(label, detail = "") {
  checks++; failures++;
  console.log(`  ${C.bad("FAIL")}  ${label}${detail ? "  " + detail : ""}`);
}
function warn(label, detail = "") {
  warnings++;
  console.log(`  ${C.warn("WARN")}  ${label}${detail ? C.dim("  " + detail) : ""}`);
}

let rpcId = 0;
async function rpc(method, params) {
  const res = await fetch(RPC, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: ++rpcId, method, params })
  });
  const j = await res.json();
  if (j.error) throw new Error(`${method}: ${j.error.message}`);
  return j.result;
}

// --- ABI helpers ------------------------------------------------------------
const {
  selector, padAddr, padUint, decodeUint, decodeAddr, decodeString
} = require("./lib/abi.js");

async function call(to, sig, args = "") {
  return rpc("eth_call", [{ to, data: selector(sig) + args }, "latest"]);
}
// --- checks -----------------------------------------------------------------

async function checkToken(label, addr, expectSymbol, expectDecimals, nameMustInclude) {
  if (!addr || addr === ZERO) { warn(`${label} not configured`); return; }
  try {
    const sym = decodeString(await call(addr, "symbol()"));
    const dec = Number(decodeUint(await call(addr, "decimals()")));
    let name = "";
    try { name = decodeString(await call(addr, "name()")); } catch { /* optional */ }

    const symOk = sym.toUpperCase() === expectSymbol.toUpperCase();
    const decOk = expectDecimals == null || dec === expectDecimals;
    const nameOk = !nameMustInclude || name.toLowerCase().includes(nameMustInclude.toLowerCase());

    if (symOk && decOk && nameOk) {
      pass(`${label.padEnd(22)} ${addr}`, `${sym} · ${dec}d${name ? " · " + name : ""}`);
    } else {
      const why = [
        !symOk ? `symbol=${sym} expected ${expectSymbol}` : null,
        !decOk ? `decimals=${dec} expected ${expectDecimals}` : null,
        !nameOk ? `name="${name}" missing "${nameMustInclude}" — possible copycat token` : null
      ].filter(Boolean).join("; ");
      fail(`${label.padEnd(22)} ${addr}`, why);
    }
  } catch (e) {
    fail(`${label.padEnd(22)} ${addr}`, e.message);
  }
}

async function checkFeed(label, addr) {
  if (!addr || addr === ZERO) { warn(`${label} not configured`); return; }
  try {
    const dec = Number(decodeUint(await call(addr, "decimals()")));
    const raw = (await call(addr, "latestRoundData()")).replace("0x", "");
    const answer = BigInt("0x" + raw.slice(64, 128));
    const updatedAt = Number(BigInt("0x" + raw.slice(192, 256)));
    const ageH = ((Date.now() / 1000 - updatedAt) / 3600).toFixed(1);
    const price = Number(answer) / 10 ** dec;

    if (dec !== 8) { fail(`${label.padEnd(22)} ${addr}`, `decimals=${dec}, expected 8`); return; }
    if (answer <= 0n) { fail(`${label.padEnd(22)} ${addr}`, `non-positive answer`); return; }
    if (Number(ageH) > 96) {
      fail(`${label.padEnd(22)} ${addr}`, `stale: last update ${ageH}h ago`);
      return;
    }
    // Equity feeds legitimately go quiet overnight and at weekends.
    if (Number(ageH) > 26) warn(`${label} last update ${ageH}h ago (market closed?)`);
    pass(`${label.padEnd(22)} ${addr}`, `$${price.toLocaleString(undefined, { maximumFractionDigits: 2 })} · ${ageH}h ago`);
  } catch (e) {
    fail(`${label.padEnd(22)} ${addr}`, e.message);
  }
}

async function checkUniswap(u, wethAddr) {
  if (!u.factory || u.factory === ZERO) { warn("uniswap not configured"); return; }
  const wants = [
    ["positionManager", u.positionManager],
    ["router (SwapRouter02)", u.router],
    ["quoter (QuoterV2)", u.quoter]
  ];
  for (const [label, addr] of wants) {
    if (!addr || addr === ZERO) { warn(`uniswap.${label} not configured`); continue; }
    try {
      const f = decodeAddr(await call(addr, "factory()"));
      if (f.toLowerCase() === u.factory.toLowerCase()) {
        pass(`uniswap ${label.padEnd(13)} ${addr}`, `factory ok`);
      } else {
        fail(`uniswap ${label.padEnd(13)} ${addr}`, `factory()=${f}, config says ${u.factory}`);
      }
    } catch (e) {
      fail(`uniswap ${label.padEnd(13)} ${addr}`, e.message);
    }
  }

  try {
    const w = decodeAddr(await call(u.positionManager, "WETH9()"));
    if (w.toLowerCase() === wethAddr.toLowerCase()) pass("uniswap NPM.WETH9()", w);
    else fail("uniswap NPM.WETH9()", `${w} != configured WETH ${wethAddr}`);
  } catch (e) { warn("uniswap NPM.WETH9() unreadable", e.message); }

  // The selector check that matters: SwapRouter02 vs SwapRouter v1.
  try {
    const code = await rpc("eth_getCode", [u.router, "latest"]);
    const s02 = selector("exactInputSingle((address,address,uint24,address,uint256,uint256,uint160))").slice(2);
    const s01 = selector("exactInputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))").slice(2);
    const has02 = code.includes(s02);
    const has01 = code.includes(s01);
    if (has02 && !has01) {
      pass("router ABI shape", "SwapRouter02 (no deadline) — matches IUniswapV3Router.sol");
    } else if (has01 && !has02) {
      fail("router ABI shape",
        "deployed router is SwapRouter v1 (WITH deadline), but src/interfaces/external/IUniswapV3Router.sol " +
        "is the SwapRouter02 shape. Every protocol swap will revert. Re-add the deadline field.");
    } else {
      warn("router ABI shape", `ambiguous (has02=${has02} has01=${has01}) — inspect manually`);
    }
  } catch (e) { warn("router bytecode unreadable", e.message); }
}

// The senior tranche's yield comes from here, so a wrong address is not a
// degraded launch — it is a launch where sUSDR earns nothing. Verify the full
// ERC-4626 surface the adapter actually calls, not just that the address exists.
async function checkYieldVault(cfg) {
  const vault = cfg.yieldVenues?.sparkSavingsUSDG;
  const usdg = cfg.tokens.USDG;
  if (!vault || vault === ZERO) {
    warn("yieldVenues.sparkSavingsUSDG unset", "senior tranche would launch with no lending yield");
    return;
  }

  try {
    const a = decodeAddr(await call(vault, "asset()"));
    if (a.toLowerCase() === usdg.toLowerCase()) pass("yield vault asset()", "USDG");
    else return fail("yield vault asset()", `${a} != USDG — ERC4626Adapter constructor will revert`);
  } catch (e) {
    return fail("yield vault asset()", `reverted (${e.message}) — not an ERC-4626`);
  }

  try {
    const ta = decodeUint(await call(vault, "totalAssets()"));
    if (ta > 1_000_000n * 10n ** 6n) pass("yield vault totalAssets()", `${(Number(ta) / 1e6).toLocaleString()} USDG`);
    else fail("yield vault totalAssets()", `only ${Number(ta) / 1e6} USDG — too thin to rely on`);
  } catch (e) { fail("yield vault totalAssets()", e.message); }

  // Share price above par is the on-chain evidence that the venue pays yield.
  try {
    const px = decodeUint(await call(vault, "convertToAssets(uint256)", padUint(10n ** 6n)));
    if (px >= 10n ** 6n) pass("yield vault share price", `1 share = ${(Number(px) / 1e6).toFixed(6)} USDG`);
    else fail("yield vault share price", `${Number(px) / 1e6} < 1.0 — vault has taken a loss`);
  } catch (e) { fail("yield vault convertToAssets()", e.message); }

  // syrupUSDG looks like a vault by name only. Assert it still is not one, so
  // the note in addresses.js cannot quietly go stale.
  const syrup = cfg.yieldVenues?.syrupUSDG_NOT_4626;
  if (syrup && syrup !== ZERO) {
    try {
      await call(syrup, "asset()");
      warn("syrupUSDG now answers asset()", "it may have become a real vault — re-evaluate");
    } catch { pass("syrupUSDG still not an ERC-4626", "as documented"); }
  }
}

async function checkPools(cfg) {
  const { factory } = cfg.uniswap;
  const usdg = cfg.tokens.USDG;
  if (!factory || factory === ZERO || !usdg || usdg === ZERO) return;

  for (const [ticker, meta] of Object.entries(cfg.pools || {})) {
    const token = ticker === "WETH" ? cfg.tokens.WETH : cfg.stocks[ticker];
    if (!token || token === ZERO) { warn(`pool ${ticker}: token not configured`); continue; }
    try {
      const args = padAddr(token) + padAddr(usdg) + padUint(meta.feeTier);
      const pool = decodeAddr(await call(factory, "getPool(address,address,uint24)", args));
      if (pool.toLowerCase() !== meta.pool.toLowerCase()) {
        fail(`pool ${ticker}/USDG @${meta.feeTier}`, `factory says ${pool}, config says ${meta.pool}`);
        continue;
      }
      const bal = decodeUint(await call(usdg, "balanceOf(address)", padAddr(pool)));
      if (bal === 0n) { fail(`pool ${ticker}/USDG @${meta.feeTier}`, `pool holds 0 USDG — no liquidity`); continue; }
      pass(`pool ${(ticker + "/USDG @" + meta.feeTier).padEnd(20)} ${pool}`,
           `${(Number(bal) / 1e6).toLocaleString(undefined, { maximumFractionDigits: 0 })} USDG`);
    } catch (e) {
      fail(`pool ${ticker}/USDG @${meta.feeTier}`, e.message);
    }
  }
}

// --- main -------------------------------------------------------------------

(async () => {
  console.log(`\nVerifying ${cfg.name} (chain ${CHAIN_ID})`);
  console.log(`RPC: ${RPC}\n`);

  const onChainId = Number(decodeUint(await rpc("eth_chainId", [])));
  if (onChainId !== CHAIN_ID) {
    console.error(C.bad(`\nRPC reports chain ${onChainId}, expected ${CHAIN_ID}. Aborting.\n`));
    process.exit(1);
  }
  const block = Number(decodeUint(await rpc("eth_blockNumber", [])));
  console.log(C.dim(`chainId ${onChainId} · block ${block.toLocaleString()}\n`));

  console.log("Base tokens");
  await checkToken("tokens.USDG", cfg.tokens.USDG, "USDG", 6);
  await checkToken("tokens.WETH", cfg.tokens.WETH, "WETH", 18);

  console.log("\nUniswap V3");
  await checkUniswap(cfg.uniswap, cfg.tokens.WETH);

  console.log("\nChainlink feeds");
  for (const [k, v] of Object.entries(cfg.chainlink)) await checkFeed(`chainlink.${k}`, v);

  console.log("\nTokenized equities (basket)");
  for (const [k, v] of Object.entries(cfg.stocks)) {
    // The issuer marker is what separates the real token from the copycats.
    await checkToken(`stocks.${k}`, v, k, 18, "Robinhood");
  }

  console.log("\nExisting Uniswap V3 pools");
  await checkPools(cfg);

  console.log("\nSenior yield venue");
  await checkYieldVault(cfg);

  console.log(
    `\n${failures === 0 ? C.ok("ALL CHECKS PASSED") : C.bad(`${failures} FAILURE(S)`)}` +
    ` — ${checks} checks, ${warnings} warning(s)\n`
  );
  process.exit(failures === 0 ? 0 : 1);
})().catch((e) => {
  console.error(C.bad(`\nfatal: ${e.message}\n`));
  process.exit(1);
});
