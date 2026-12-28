#!/usr/bin/env node
/**
 * ticks.js — compute the Uniswap V3 tick range for the RWAX launch position.
 *
 *   node script/ticks.js --rwax <wei> --quote <native> --quote-decimals 6 \
 *                        --rwax-is-token0 <true|false> --fee 3000 --band 20
 *
 * Prints shell-eval-able assignments:
 *
 *   TICK_LOWER=-887220
 *   TICK_UPPER=887220
 *   PRICE_PER_RWAX=0.0000019
 *   ...
 *
 * WHY OFF-CHAIN: going from a price to a tick needs log_1.0001(price), which is
 * a large amount of fixed-point Solidity for something the deployer can compute
 * once, verify by eye, and pass in. Going the other way (tick -> price) IS done
 * on-chain, inside BootstrapLP's sqrtPriceX96 check, so a wrong tick here still
 * cannot make the pool open at an unexpected price.
 *
 * A note on `--band`: this is a concentrated-liquidity range, expressed as ±%
 * around the launch price. Narrower means deeper book at spot but the position
 * goes fully one-sided as soon as price leaves the range. 20% is a reasonable
 * launch default. Pass `--band full` for the full-range position (equivalent to
 * a V2 pool), which never goes out of range but spreads capital very thin.
 */

const args = process.argv.slice(2);
function arg(name, dflt) {
  const i = args.indexOf(`--${name}`);
  if (i === -1) return dflt;
  return args[i + 1];
}

const TICK_SPACING = { 100: 1, 500: 10, 3000: 60, 10000: 200 };
const MIN_TICK = -887272;
const MAX_TICK = 887272;

const rwaxAmount = BigInt(arg("rwax", "0"));
const quoteAmount = BigInt(arg("quote", "0"));
const quoteDecimals = Number(arg("quote-decimals", "6"));
const rwaxDecimals = Number(arg("rwax-decimals", "18"));
const rwaxIsToken0 = String(arg("rwax-is-token0", "true")) === "true";
const fee = Number(arg("fee", "3000"));
const bandRaw = String(arg("band", "20"));

if (rwaxAmount <= 0n || quoteAmount <= 0n) {
  console.error("ticks.js: --rwax and --quote must both be > 0");
  process.exit(1);
}
const spacing = TICK_SPACING[fee];
if (!spacing) {
  console.error(`ticks.js: unsupported fee tier ${fee} (want 100/500/3000/10000)`);
  process.exit(1);
}

// Uniswap price is token1/token0 in RAW units.
const amount0 = rwaxIsToken0 ? rwaxAmount : quoteAmount;
const amount1 = rwaxIsToken0 ? quoteAmount : rwaxAmount;

// Use floats only for the log; the on-chain sqrtPriceX96 is computed exactly
// from the integer amounts, and BootstrapLP rejects a pool that lands outside
// the tolerance band, so float drift here is fenced in.
const rawPrice = Number(amount1) / Number(amount0);
const currentTick = Math.log(rawPrice) / Math.log(1.0001);

let tickLower, tickUpper;
if (bandRaw === "full") {
  tickLower = Math.ceil(MIN_TICK / spacing) * spacing;
  tickUpper = Math.floor(MAX_TICK / spacing) * spacing;
} else {
  const band = Number(bandRaw) / 100;
  if (!(band > 0 && band < 1)) {
    console.error("ticks.js: --band must be a percent in (0,100) or the word 'full'");
    process.exit(1);
  }
  // ±band% in price space -> ± log_1.0001(1±band) in tick space.
  const lowerTick = currentTick + Math.log(1 - band) / Math.log(1.0001);
  const upperTick = currentTick + Math.log(1 + band) / Math.log(1.0001);
  tickLower = Math.floor(lowerTick / spacing) * spacing;
  tickUpper = Math.ceil(upperTick / spacing) * spacing;
  tickLower = Math.max(tickLower, Math.ceil(MIN_TICK / spacing) * spacing);
  tickUpper = Math.min(tickUpper, Math.floor(MAX_TICK / spacing) * spacing);
}

if (tickLower >= tickUpper) {
  console.error("ticks.js: computed empty range; widen --band");
  process.exit(1);
}

// How much of each side the position will ACTUALLY consume.
//
// A concentrated range quantised to tick spacing is not symmetric around the
// current price, so Uniswap takes all of the binding token and only part of the
// other — with the launch defaults, 100% of the RWAX and ~82% of the WETH. The
// leftover is swept back to the deployer by BootstrapLP.
//
// This matters because the mint's `amountMin` guards were being derived from
// the DESIRED amounts, which asks Uniswap to consume ~99% of both sides. That
// is unsatisfiable by construction, and the seed reverts with "Price slippage
// check" every time. Deriving them from the expected amounts keeps a real
// guard against the pool price having moved, without demanding the impossible.
const sqrtAt = (t) => Math.pow(1.0001, t / 2);
const sqP = Math.sqrt(rawPrice);
const sqA = sqrtAt(tickLower);
const sqB = sqrtAt(tickUpper);

const liq0 = Number(amount0) / (1 / sqP - 1 / sqB);
const liq1 = Number(amount1) / (sqP - sqA);
const L = Math.min(liq0, liq1);

const expected0 = BigInt(Math.floor(L * (1 / sqP - 1 / sqB)));
const expected1 = BigInt(Math.floor(L * (sqP - sqA)));

// Human-readable launch price, decimal-adjusted.
const rwaxWhole = Number(rwaxAmount) / 10 ** rwaxDecimals;
const quoteWhole = Number(quoteAmount) / 10 ** quoteDecimals;
const pricePerRwax = quoteWhole / rwaxWhole;

// The quote asset is WETH, so the raw price is denominated in ETH. `--quote-usd`
// converts it so the operator reads a launch price and FDV in dollars — the
// numbers an actual decision gets made on. Without it we would print an FDV of
// "0.02", which is an invitation to misread the launch by three orders of
// magnitude.
const quoteUsd = Number(arg("quote-usd", "0"));
const priceUsd = quoteUsd > 0 ? pricePerRwax * quoteUsd : null;
const fdv = (priceUsd ?? pricePerRwax) * 1e9; // against a 1B supply

console.log(`TICK_LOWER=${tickLower}`);
console.log(`TICK_UPPER=${tickUpper}`);
console.log(`CURRENT_TICK=${Math.round(currentTick)}`);
console.log(`TICK_SPACING=${spacing}`);
console.log(`PRICE_PER_RWAX=${(priceUsd ?? pricePerRwax).toPrecision(8)}`);
console.log(`PRICE_PER_RWAX_QUOTE=${pricePerRwax.toPrecision(8)}`);
console.log(`QUOTE_USD=${quoteUsd || ""}`);
console.log(`RWAX_IN_POOL=${rwaxWhole}`);
console.log(`QUOTE_IN_POOL=${quoteWhole}`);
console.log(`IMPLIED_FDV_1B=${Math.round(fdv)}`);
console.log(`PRICE_UNITS=${JSON.stringify(priceUsd !== null ? "USD" : "quote token")}`);
console.log(`RANGE_DESC=${JSON.stringify(bandRaw === "full" ? "full range" : `+/-${bandRaw}% around launch price`)}`);
console.log(`EXPECTED_AMOUNT0=${expected0}`);
console.log(`EXPECTED_AMOUNT1=${expected1}`);
console.log(`PCT_TOKEN0_USED=${((Number(expected0) / Number(amount0)) * 100).toFixed(2)}`);
console.log(`PCT_TOKEN1_USED=${((Number(expected1) / Number(amount1)) * 100).toFixed(2)}`);
