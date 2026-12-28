#!/usr/bin/env node
/**
 * sync-frontend.js — write deployed addresses into the Next.js app.
 *
 *     node script/sync-frontend.js 4663
 *
 * Reads deployments/<chainId>.json (written by Deploy.s.sol / BootstrapLP.s.sol)
 * plus the external addresses in script/addresses.js, and regenerates
 * web/lib/addresses.ts.
 *
 * This is the single seam between "what got deployed" and "what the site
 * talks to". It is generated, never hand-edited: after any redeploy, re-run
 * this and the frontend follows automatically.
 */

const fs = require("fs");
const path = require("path");
const { byChainId, BASKET } = require("./addresses.js");

const ZERO = "0x0000000000000000000000000000000000000000";
const ROOT = path.join(__dirname, "..");
const OUT = path.join(ROOT, "web", "lib", "addresses.ts");

const chainId = Number(process.argv[2] || 4663);

function loadDeployment(id) {
  const p = path.join(ROOT, "deployments", `${id}.json`);
  if (!fs.existsSync(p)) return null;
  return JSON.parse(fs.readFileSync(p, "utf8"));
}

function block(id) {
  const ext = byChainId[id];
  if (!ext) return null;
  const d = loadDeployment(id) || {};
  const get = (k) => d[k] || ZERO;

  const basket = BASKET.map((b) => ({
    ...b,
    token: ext.stocks[b.ticker] || ZERO,
    feed: ext.chainlink[`${b.ticker}_USD`] || ZERO,
    feeTier: ext.pools?.[b.ticker]?.feeTier ?? 3000
  }));

  return {
    chainId: id,
    name: ext.name,
    explorer: ext.explorer,
    deployed: !!loadDeployment(id),
    protocol: {
      rwax: get("rwax"),
      usdr: get("usdr"),
      sUSDR: get("sUSDR"),
      treasury: get("treasury"),
      navOracle: get("navOracle"),
      buffer: get("buffer"),
      yieldAdapter: get("yieldAdapter"),
      stockBasketAdapter: get("stockBasketAdapter"),
      yieldDistributor: get("yieldDistributor"),
      pegController: get("pegController"),
      juniorATM: get("juniorATM"),
      strategicReserve: get("strategicReserve"),
      feeSplitter: get("feeSplitter"),
      staking: get("staking"),
      liquidityManager: get("liquidityManager"),
      issuer: get("issuer"),
      zapper: get("zapper"),
      usdrZapper: get("usdrZapper"),
      twapProvider: get("twapProvider")
    },
    external: {
      usdg: ext.tokens.USDG,
      weth: ext.tokens.WETH,
      usdgUsdFeed: ext.chainlink.USDG_USD,
      ethUsdFeed: ext.chainlink.ETH_USD,
      uniswapFactory: ext.uniswap.factory,
      uniswapRouter: ext.uniswap.router,
      uniswapQuoter: ext.uniswap.quoter,
      uniswapNPM: ext.uniswap.positionManager
    },
    pool: {
      rwaxUsdg: d.poolRwaxQuote || ZERO,
      tokenId: String(d.poolTokenId ?? "0"),
      feeTier: ext.launch?.feeTier ?? 3000
    },
    basket
  };
}

const chains = [4663, 46630].map(block).filter(Boolean);

const banner = `// GENERATED FILE — do not edit by hand.
//
// Produced by \`node script/sync-frontend.js <chainId>\`, which merges:
//   • deployments/<chainId>.json  — written by script/Deploy.s.sol and
//     script/BootstrapLP.s.sol during the launch
//   • script/addresses.js         — the external, on-chain-verified addresses
//
// Re-run after every deploy. Editing this file directly will be overwritten.
//
// Last synced: chain ${chainId}${loadDeployment(chainId) ? "" : " (no deployment record yet — protocol addresses are zero)"}
`;

const ts = `${banner}
export type Address = \`0x\${string}\`;

export type ProtocolAddresses = {
  rwax: Address; usdr: Address; sUSDR: Address; treasury: Address;
  navOracle: Address; buffer: Address; yieldAdapter: Address;
  stockBasketAdapter: Address; yieldDistributor: Address;
  pegController: Address; juniorATM: Address; strategicReserve: Address;
  feeSplitter: Address; staking: Address; liquidityManager: Address;
  issuer: Address; zapper: Address; usdrZapper: Address; twapProvider: Address;
};

export type ExternalAddresses = {
  usdg: Address; weth: Address; usdgUsdFeed: Address; ethUsdFeed: Address;
  uniswapFactory: Address; uniswapRouter: Address; uniswapQuoter: Address;
  uniswapNPM: Address;
};

export type BasketEntry = {
  ticker: string; name: string; targetWeightBps: number;
  token: Address; feed: Address; feeTier: number;
};

export type ChainConfig = {
  chainId: number;
  name: string;
  explorer: string;
  /** False until the launch has actually run for this chain. */
  deployed: boolean;
  protocol: ProtocolAddresses;
  external: ExternalAddresses;
  pool: { rwaxUsdg: Address; tokenId: string; feeTier: number };
  basket: BasketEntry[];
};

export const CHAINS: Record<number, ChainConfig> = ${JSON.stringify(
  Object.fromEntries(chains.map((c) => [c.chainId, c])),
  null,
  2
)} as unknown as Record<number, ChainConfig>;

export const DEFAULT_CHAIN_ID = 4663;

export function getChain(chainId?: number): ChainConfig {
  return CHAINS[chainId ?? DEFAULT_CHAIN_ID] ?? CHAINS[DEFAULT_CHAIN_ID];
}

export function getAddresses(chainId?: number): ProtocolAddresses {
  return getChain(chainId).protocol;
}

export function getExternal(chainId?: number): ExternalAddresses {
  return getChain(chainId).external;
}

export function getBasket(chainId?: number): BasketEntry[] {
  return getChain(chainId).basket;
}

/** True when the protocol has been deployed to this chain. */
export function isLive(chainId?: number): boolean {
  return getChain(chainId).deployed;
}

export function explorerAddress(chainId: number, addr: string): string {
  return \`\${getChain(chainId).explorer}/address/\${addr}\`;
}

export function explorerTx(chainId: number, hash: string): string {
  return \`\${getChain(chainId).explorer}/tx/\${hash}\`;
}
`;

fs.mkdirSync(path.dirname(OUT), { recursive: true });
fs.writeFileSync(OUT, ts);

const dep = loadDeployment(chainId);
console.log(`wrote ${path.relative(ROOT, OUT)}`);
console.log(`  chains: ${chains.map((c) => c.chainId).join(", ")}`);
console.log(`  chain ${chainId}: ${dep ? "deployment found" : "NO deployment record — protocol addresses are zero"}`);
if (dep) {
  console.log(`  rwax: ${dep.rwax}`);
  console.log(`  pool: ${dep.poolRwaxQuote || "(not seeded yet)"}`);
}
