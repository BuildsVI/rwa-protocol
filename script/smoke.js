#!/usr/bin/env node
/**
 * smoke.js — read-only post-launch sanity pass.
 *
 *     node script/smoke.js 4663
 *
 * Every check is an `eth_call`. Nothing is signed, nothing is spent, so this is
 * safe to run against mainnet at any time — including on a cron as a liveness
 * monitor.
 *
 * It asserts the things that are easy to get wrong at launch and expensive to
 * discover later: that the module registry resolves, that the USDR mint
 * whitelist was granted, that the FeeSplitter is allowed to pay the staking
 * contract, that the oracle is not permanently reverting, and that the pool is
 * real and held by the LiquidityManager.
 *
 * Exit code is 0 only when every hard check passes. Warnings are expected
 * states (market closed, LP not locked yet, peg engine still disabled).
 */

const fs = require("fs");
const path = require("path");
const { byChainId } = require("./addresses.js");
const {
  makeClient, padAddr, decodeUint, decodeBool, decodeAddr
} = require("./lib/abi.js");

const chainId = Number(process.argv[2] || 4663);
const cfg = byChainId[chainId];
if (!cfg) { console.error(`unknown chain ${chainId}`); process.exit(1); }

const RPC = process.env.RPC_URL || cfg.rpcUrl;
const ZERO = "0x0000000000000000000000000000000000000000";
const depPath = path.join(__dirname, "..", "deployments", `${chainId}.json`);
if (!fs.existsSync(depPath)) {
  console.error(`no deployment record at ${depPath} — run ./script/launch.sh deploy first`);
  process.exit(1);
}
const D = JSON.parse(fs.readFileSync(depPath, "utf8"));
const { tryCall, rpc } = makeClient(RPC);

const C = {
  ok: (s) => `\x1b[32m${s}\x1b[0m`, bad: (s) => `\x1b[31m${s}\x1b[0m`,
  warn: (s) => `\x1b[33m${s}\x1b[0m`, dim: (s) => `\x1b[2m${s}\x1b[0m`,
  b: (s) => `\x1b[1m${s}\x1b[0m`
};
let fails = 0, warns = 0, n = 0;
const pass = (l, d = "") => { n++; console.log(`  ${C.ok("PASS")}  ${l}${d ? C.dim("  " + d) : ""}`); };
const fail = (l, d = "") => { n++; fails++; console.log(`  ${C.bad("FAIL")}  ${l}${d ? "  " + d : ""}`); };
const warn = (l, d = "") => { warns++; console.log(`  ${C.warn("WARN")}  ${l}${d ? C.dim("  " + d) : ""}`); };
const eq = (a, b) => !!a && !!b && a.toLowerCase() === b.toLowerCase();
const set = (a) => a && a !== ZERO;

(async () => {
  console.log(`\n${C.b("Smoke test")} — ${cfg.name} (chain ${chainId})`);
  console.log(C.dim(`RPC ${RPC}`));
  console.log(C.dim(`deployment ${path.relative(process.cwd(), depPath)}\n`));

  // ---- 1. Tokens -----------------------------------------------------------
  console.log(C.b("Tokens"));
  for (const [key, sym, dec] of [["rwax", "RWAX", 18], ["usdr", "USDR", 18], ["sUSDR", "sUSDR", 18]]) {
    const a = D[key];
    if (!set(a)) { fail(`${sym} deployed`, "zero address in deployment record"); continue; }
    const r = await tryCall(a, "decimals()");
    if (r.error) { fail(`${sym} readable`, r.error); continue; }
    const got = Number(decodeUint(r.data));
    got === dec
      ? pass(`${sym.padEnd(6)} ${a}`, `${got} decimals`)
      : fail(`${sym} decimals`, `got ${got}, want ${dec}`);
  }

  const sup = await tryCall(D.rwax, "totalSupply()");
  if (!sup.error) {
    const whole = decodeUint(sup.data) / 10n ** 18n;
    whole === 1_000_000_000n
      ? pass("RWAX supply", "1,000,000,000")
      : warn("RWAX supply", `${whole.toLocaleString()} — expected 1B unless the ATM has minted`);
  }

  // ---- 2. Registry ---------------------------------------------------------
  console.log(`\n${C.b("Module registry")}`);
  const fin = await tryCall(D.rwax, "isFinalized()");
  if (!fin.error) {
    decodeBool(fin.data)
      ? pass("RWAX.isFinalized()", "registry immutable")
      : fail("RWAX.isFinalized()", "registry still mutable — the factory never finalized");
  }
  for (const [sig, key] of [
    ["treasury()", "treasury"], ["usdr()", "usdr"], ["sUSDR()", "sUSDR"],
    ["navOracle()", "navOracle"], ["buffer()", "buffer"],
    ["juniorATM()", "juniorATM"], ["pegController()", "pegController"],
    ["yieldDistributor()", "yieldDistributor"]
  ]) {
    const r = await tryCall(D.rwax, sig);
    if (r.error) { fail(`RWAX.${sig}`, r.error); continue; }
    eq(decodeAddr(r.data), D[key])
      ? pass(`RWAX.${sig.padEnd(20)}`, "matches deployment record")
      : fail(`RWAX.${sig}`, `${decodeAddr(r.data)} != ${D[key]}`);
  }
  const gov = await tryCall(D.rwax, "governor()");
  if (!gov.error) pass("RWAX.governor()", decodeAddr(gov.data));

  // ---- 3. Wiring that silently kills the protocol --------------------------
  console.log(`\n${C.b("Critical wiring")}`);
  for (const [label, addr] of [["Issuer", D.issuer], ["USDRZapper", D.usdrZapper]]) {
    if (!set(addr)) { warn(`${label} not deployed`); continue; }
    const r = await tryCall(D.usdr, "isWhitelisted(address)", padAddr(addr));
    if (r.error) { fail(`USDR.isWhitelisted(${label})`, r.error); continue; }
    decodeBool(r.data)
      ? pass(`USDR.isWhitelisted(${label})`, "senior entry open")
      : fail(`USDR.isWhitelisted(${label})`, "NOT whitelisted — every mint through it reverts NotWhitelisted");
  }
  if (set(D.staking) && set(D.feeSplitter)) {
    const r = await tryCall(D.staking, "distributor()");
    if (!r.error) {
      eq(decodeAddr(r.data), D.feeSplitter)
        ? pass("RWAXStaking.distributor", "== FeeSplitter")
        : fail("RWAXStaking.distributor",
               `${decodeAddr(r.data)} != FeeSplitter — FeeSplitter.distribute() reverts NotDistributor`);
    }
    const rt = await tryCall(D.staking, "rewardsToken()");
    if (!rt.error) {
      eq(decodeAddr(rt.data), cfg.tokens.USDG)
        ? pass("RWAXStaking.rewardsToken", "USDG")
        : fail("RWAXStaking.rewardsToken", decodeAddr(rt.data));
    }
  }
  if (set(D.twapProvider) && set(D.navOracle)) {
    const r = await tryCall(D.navOracle, "rwaxProvider()");
    if (!r.error) {
      eq(decodeAddr(r.data), D.twapProvider)
        ? pass("NAVOracle.rwaxProvider", "TWAP wired — ATM premium can be non-zero")
        : warn("NAVOracle.rwaxProvider",
               "unset — rwaxUsd() falls back to NAV, so premium is pinned at 0 and JuniorATM.execute() always reverts PremiumTooLow. Run ./script/launch.sh configure");
    }
  }

  // ---- 3b. Swap routes -----------------------------------------------------
  // Pairing RWAX against WETH means nothing between RWAX and the accounting
  // unit is single-hop any more. Each route below is silently dead until
  // `configure` sets it, and each fails at the worst possible moment: the
  // first time a user or the ATM actually needs it.
  console.log(`\n${C.b("Swap routes (RWAX/WETH topology)")}`);

  // A configured `bytes` path returns a non-empty ABI-encoded string.
  const hasPath = (data) => {
    if (!data || data === "0x") return false;
    try { return Number(BigInt("0x" + data.slice(2).slice(64, 128))) > 0; }
    catch { return false; }
  };

  if (set(D.juniorATM)) {
    const r = await tryCall(D.juniorATM, "swapPath()");
    !r.error && hasPath(r.data)
      ? pass("JuniorATM.swapPath", "set — RWAX → WETH → USDG")
      : fail("JuniorATM.swapPath",
             "empty — the ATM would try a single-hop RWAX/USDG pool that does not exist, so execute() reverts. Run ./script/launch.sh configure");
  }

  if (set(D.zapper)) {
    const r = await tryCall(D.zapper, "pathToRwax(address)", padAddr(cfg.tokens.USDG));
    !r.error && hasPath(r.data)
      ? pass("RWAXZapper USDG route", "set — USDG → WETH → RWAX")
      : warn("RWAXZapper USDG route",
             "unset — buying RWAX with USDG reverts. ETH buys are unaffected (single-hop).");
  }

  if (set(D.usdrZapper)) {
    const inP = await tryCall(D.usdrZapper, "swapPathToUsdg(address)", padAddr(cfg.tokens.WETH));
    !inP.error && hasPath(inP.data)
      ? pass("USDRZapper WETH-in route", "set — ETH deposits work")
      : fail("USDRZapper WETH-in route",
             "unset — zapInETH() reverts VenueDisabled, so the senior tranche has no ETH entry");

    const outP = await tryCall(D.usdrZapper, "swapPathUsdgToWeth()");
    !outP.error && hasPath(outP.data)
      ? pass("USDRZapper ETH-out route", "set — ETH exits work")
      : fail("USDRZapper ETH-out route",
             "unset — zapOutToETH() reverts, so users can enter with ETH but not leave with it");
  }

  // ---- 4. Oracle -----------------------------------------------------------
  console.log(`\n${C.b("Oracle & breakers")}`);
  const health = await tryCall(D.navOracle, "assertHealthy()");
  if (health.error) {
    /CircuitBreaker|0x/.test(health.error) && /market|closed|EQUITY/i.test(health.error)
      ? warn("NAVOracle.assertHealthy()", "EQUITY_MARKET_CLOSED — expected outside NYSE hours")
      : warn("NAVOracle.assertHealthy()", `reverts: ${health.error.slice(0, 120)}`);
  } else {
    pass("NAVOracle.assertHealthy()", "all breakers clear");
  }
  const rv = await tryCall(D.treasury, "redemptionValue()");
  if (!rv.error) {
    const v = Number(decodeUint(rv.data)) / 1e18;
    v >= 0.95
      ? pass("Treasury.redemptionValue()", `$${v.toFixed(4)} per USDR`)
      : fail("Treasury.redemptionValue()", `$${v.toFixed(4)} — below the 5% band`);
  }

  // ---- 5. Basket -----------------------------------------------------------
  console.log(`\n${C.b("Equity basket")}`);
  if (!set(D.stockBasketAdapter)) {
    warn("StockBasketAdapter not deployed");
  } else {
    const cnt = await tryCall(D.stockBasketAdapter, "stockCount()");
    if (!cnt.error) {
      const c = Number(decodeUint(cnt.data));
      if (c === 9) pass("stockCount()", "9 equities registered");
      else if (c === 0) fail("stockCount()", "0 — run ./script/launch.sh configure");
      else warn("stockCount()", `${c} (expected 9)`);
    }
    const open = await tryCall(D.stockBasketAdapter, "allFeedsOpen()");
    if (!open.error) {
      decodeBool(open.data)
        ? pass("allFeedsOpen()", "feeds fresh — ATM and poke() can run")
        : warn("allFeedsOpen()", "false — market closed or a feed is stale; ATM and poke() are frozen by design");
    }
  }

  // ---- 6. Liquidity --------------------------------------------------------
  console.log(`\n${C.b("Liquidity")}`);
  if (!set(D.poolRwaxQuote)) {
    fail("RWAX/WETH pool", "not created — run ./script/launch.sh liquidity");
  } else {
    const liq = await tryCall(D.poolRwaxQuote, "liquidity()");
    if (!liq.error) {
      decodeUint(liq.data) > 0n
        ? pass("pool liquidity", decodeUint(liq.data).toString())
        : fail("pool liquidity", "0 — pool exists but holds nothing");
    }
    const bal = await tryCall(cfg.tokens.USDG, "balanceOf(address)", padAddr(D.poolRwaxQuote));
    if (!bal.error) {
      const usdg = Number(decodeUint(bal.data)) / 1e6;
      console.log(C.dim(`        book depth: ${usdg.toLocaleString(undefined, { maximumFractionDigits: 2 })} USDG`));
    }
    const tid = await tryCall(D.liquidityManager, "tokenId()");
    if (!tid.error) {
      decodeUint(tid.data) > 0n
        ? pass("LiquidityManager holds position", `tokenId ${decodeUint(tid.data)}`)
        : fail("LiquidityManager.tokenId()", "0 — position was not seeded through the manager");
    }
    const lock = await tryCall(D.liquidityManager, "lockedUntil()");
    if (!lock.error) {
      const u = Number(decodeUint(lock.data));
      u === 0
        ? warn("LP not locked", "call LiquidityManager.lockUntil(now + 90d) once satisfied")
        : pass("LP locked until", new Date(u * 1000).toISOString());
    }
  }

  // ---- 7. Peg engine -------------------------------------------------------
  console.log(`\n${C.b("Peg engine")}`);
  const poke = await tryCall(D.pegController, "pokeEnabled()");
  if (!poke.error) {
    decodeBool(poke.data)
      ? pass("PegController.pokeEnabled()", "engine live")
      : warn("PegController.pokeEnabled()", "false — expected right after launch; enable once oracles are proven");
  }

  console.log(
    `\n${fails === 0 ? C.ok("SMOKE TEST PASSED") : C.bad(`${fails} FAILURE(S)`)}` +
    ` — ${n} checks, ${warns} warning(s)\n`
  );
  process.exit(fails === 0 ? 0 : 1);
})().catch((e) => { console.error(C.bad(`\nfatal: ${e.message}\n`)); process.exit(1); });
