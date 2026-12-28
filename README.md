# RWA Protocol

A par-stable, two-tranche DeFi protocol on **Robinhood Chain** (Arbitrum Orbit L2, chain id `4663`).

**Senior tranche** — `USDR`, a par-stable dollar backed by USDG collateral. `sUSDR` is the ERC-4626 wrapper that captures the yield stream through linear, JIT-resistant vesting.

**Junior tranche** — `RWAX`, an equity-like NAV token backed by a curated basket of nine tokenized equities (AAPL, TSLA, NVDA, MSFT, GOOGL, SPY, QQQ, SLV, SGOV) held via `StockBasketAdapter` and priced by Chainlink.

**Everything runs on ETH.** Buy, sell, deposit, redeem and stake all take and return the chain's native ETH. USDG is the accounting unit inside the protocol and a supported input, but a user never has to go and find some first.

Senior holders are paid first. Junior holders absorb NAV volatility from the basket in exchange for all the upside above what senior is owed.

---

## Status

| | |
|---|---|
| Contracts | 147/147 tests passing, plus 15 fork tests against live mainnet |
| External addresses | 49 checks against the live chain (`npm run verify:addresses`) |
| Senior yield venue | Spark Savings USDG — live, ~36M TVL, round-tripped on a fork |
| Frontend | builds clean, 0 npm vulnerabilities, ABIs generated from compiled artifacts |
| Deployed | **not yet** — run `./script/launch.sh` |
| Audit | none. See [Risk](#risk). |

---

## Quick start

```sh
# contracts
forge build && forge test

# verify every external address against the live chain
npm run verify:addresses

# frontend
cd web && npm install && npm run dev
```

---

## Launching

The whole launch is one script, in phases, each of which tells you what it is
about to do before it signs anything.

```sh
cp .env.launch.example .env.launch
# fill in DEPLOYER_PRIVATE_KEY — everything else is already filled and verified
$EDITOR .env.launch

./script/launch.sh preflight    # signs nothing. checks everything.
./script/launch.sh all          # deploy → liquidity → configure → verify → frontend → smoke
```

`preflight` compiles, runs the test suite, re-reads every external address
off-chain, checks your ETH against what the launch actually costs (the pool side
plus gas), reads ETH/USD off Chainlink and prints the resulting launch price and
FDV in dollars. If any of that is wrong it stops before a single transaction.

### Sizing the launch

The RWAX side of the pool costs nothing to mint, so **the ETH you put in is the
entire depth of the book**, and price and FDV are set by the ratio of the two
sides. The launch default seeds 1 ETH against 500M RWAX (50% of supply), which
at ETH ≈ $2,456 prices RWAX at ~$0.0000049 for an FDV near $4,900. Putting fewer
tokens in would raise the price without deepening the book.

Slippage on a ±20% concentrated position, driven only by the ETH side:

| ETH side | $100 buy | $500 buy | $1,000 buy |
|---|---|---|---|
| 1 ETH | 0.71% | 3.62% | 7.35% |
| 4 ETH | 0.18% | 0.89% | 1.79% |
| 10 ETH | 0.07% | 0.35% | 0.71% |

Note what this does and does not buy: depth comes only from the ETH side, so
half the supply sitting in the pool means a buyer with roughly the value of that
ETH side can take a large share of the float. That is the accepted trade for a
low entry price.

Individual phases:

| Phase | What it does |
|---|---|
| `deploy` | 19 contracts, plus the wiring without which the protocol is unusable |
| `liquidity` | creates and seeds the RWAX/WETH Uniswap V3 pool |
| `configure` | registers the 9 basket equities, wires the TWAP oracle and every swap route, seeds the Buffer |
| `verify` | source verification on Blockscout |
| `frontend` | regenerates `web/lib/addresses.ts` from the deployment record |
| `smoke` | read-only sanity pass; safe to re-run any time, including on a cron |

After the launch, and only once you are satisfied the protocol is behaving:

```sh
# 1. bring the peg engine online
ENABLE_POKE=true ./script/launch.sh configure

# 2. lock the LP for 90 days
cast send $LIQUIDITY_MANAGER "lockUntil(uint64)" $(( $(date +%s) + 7776000 )) ...

# 3. hand governance to a Safe — IRREVERSIBLE
cast send $RWAX "setGovernor(address)" $SAFE ...
```

---

## Architecture

```
  Depositor
      │ USDG
      ▼
  ┌─────────┐   mint    ┌──────┐  wrap   ┌───────┐
  │ Issuer  ├──────────►│ USDR ├────────►│ sUSDR │
  └────┬────┘           └──────┘         └───┬───┘
       │ collateral                          ▲
       ▼                                     │ dropYield
  ┌──────────┐  adapters  ┌───────────────┐  │
  │ Treasury ├───────────►│ StockBasket   │  │
  │          │            │ (AAPL…SGOV)   │  │
  └────┬─────┘            └───────────────┘  │
       │ harvest()                           │
       ▼                                     │
  ┌──────────────────┐  push()               │
  │ YieldDistributor ├───────────────────────┘
  └────────┬─────────┘
           │ spill / drawFromBuffer
           ▼
       ┌────────┐        ┌───────────────┐
       │ Buffer │◄──────►│ PegController │
       └────────┘        └───────┬───────┘
                                 │ reads
                                 ▼
                          ┌────────────┐
                          │ NAVOracle  │◄── Chainlink + Uniswap V3 TWAP
                          └─────┬──────┘
                                │ assertHealthy()
                                ▼
                          ┌────────────┐
                          │ JuniorATM  │──► FeeSplitter ──► Staking / Ops / Reserve
                          └────────────┘
```

### Why RWAX pairs against WETH

WETH is the counterparty on ~49% of this chain's Uniswap V2 pairs; USDG is on
0.6%. A RWAX/USDG pool would have been invisible to every bot, aggregator and
chart, all of which price in ETH.

The protocol still accounts in USDG internally, so RWAX's price is composed of
two hops — RWAX/WETH, then the deep WETH/USDG 0.01% pool — rather than read off
one. That composition is checked against reality in
`test/foundry/fork/TwapRouteFork.t.sol`: pricing NVDA through the WETH route
gives $218.99 against $219.10 on its direct USDG pool and $218.16 on Chainlink.

It reads the bridge pool rather than the Chainlink ETH/USD feed on purpose —
that feed is deviation-triggered and routinely hours stale on this chain.

### Modules

**Core**
- `RWAX` — junior NAV token and the protocol's module registry. Frozen at deploy by `finalize()`.
- `USDR` — senior par-stable. Whitelist-gated primary mint, denylist, 1% hard fee ceilings.
- `sUSDR` — ERC-4626 over USDR with linear yield vesting and a cooldown exit queue.
- `Treasury` — holds USDG, routes to adapters, owns all NAV accounting.

**Engine**
- `YieldDistributor` — harvest → par USDR → `sUSDR.dropYield()`. Spills to and draws from the Buffer.
- `PegController` — three-lever peg defense, once per epoch, hard-capped at 20% APR.
- `JuniorATM` — mints RWAX only above NAV, so issuance is accretive by construction.

**Support**
- `NAVOracle` — the single health gate. USDG depeg, junior underwater, equity feeds stale.
- `UniswapV3TwapProvider` — 30-minute mean-tick RWAX price, one or two hops, with a spot-deviation guard on each.
- `Buffer` — two-way smoothing reserve for the senior dividend.
- `StockBasketAdapter` — custody and rebalancing for the nine equities.
- `ERC4626Adapter` — venue-agnostic wrapper over any USDG vault; points at Spark Savings USDG at launch.

**Periphery**
- `RWAXZapper` — the junior door: `buyWithETH`, `sellForETH`, optional stake in the same tx.
- `USDRZapper` — the senior door: `zapInETH`, `zapOutToETH`, `zapOutSharesToETH`.
- `Issuer`, `RWAXStaking`, `LiquidityManager`, `FeeSplitter`, `StrategicReserve`.

Full detail: [`docs/ARCHITECTURE-v2.md`](docs/ARCHITECTURE-v2.md). Findings from the pre-launch audit: [`docs/AUDIT-FINDINGS.md`](docs/AUDIT-FINDINGS.md).

---

## Chain details

| Field | Mainnet | Testnet |
|---|---|---|
| Chain ID | 4663 | 46630 |
| RPC | `https://rpc.mainnet.chain.robinhood.com` | `https://rpc.testnet.chain.robinhood.com/rpc` |
| Explorer | `https://robinhoodchain.blockscout.com` | `https://explorer.testnet.chain.robinhood.com` |
| Collateral | USDG (Paxos, 6 dp) | mock |
| Gas token | ETH — WETH `0x0Bd7…AD73` is a real WETH9 | ETH |
| RWAX pool | RWAX/**WETH** | RWAX/WETH |
| AMM | Uniswap V3 — **SwapRouter02** | Uniswap V3 |

> **On the router.** Robinhood Chain deploys SwapRouter02, whose `exactInput*`
> structs have no `deadline` field. That changes the function selector, so the
> v1 `SwapRouter` ABI makes every protocol swap revert. `verify-addresses.js`
> checks the deployed bytecode for the right selectors on every run.

---

## Frontend

Next.js 16 App Router, React 19, wagmi 3 + viem, Tailwind. Six routes:
Overview, Senior, Junior, Stake, Vault, Docs.

Wallet connection is wagmi's EIP-6963 `injected` connector behind a bespoke
modal, not RainbowKit. Dropping RainbowKit removed the
@walletconnect / @metamask/sdk / @reown/appkit / @coinbase/cdp-sdk dependency
chain, which took the tree from 23 npm advisories (2 high) to **0**, halved the
install (839 → 417 packages), and matches what the design handoff specified.

```sh
cd web
npm install
npm run dev
```

Contract addresses come from `web/lib/addresses.ts`, which is **generated** —
`npm run sync:frontend` rebuilds it from `deployments/<chainId>.json` plus the
verified external addresses. ABIs in `web/lib/abis.ts` are likewise generated,
by `node script/gen-abis.js`, straight out of forge's compiled artifacts. If a
contract function is renamed, that script fails the build rather than letting
the UI ship a call that reverts at click time.

### Deploying to Vercel

Import the repository and deploy. **No settings, no environment variables.**

The repository root is an npm workspace containing `web`, so Vercel's default
`npm install` installs the app and its default `npm run build` builds it;
`vercel.json` points `outputDirectory` at `web/.next`. Framework detection works
because `next` is a real, hoisted dependency of the workspace root.

Verified by cloning exactly the tracked file set into an empty directory and
running Vercel's default commands: 413 packages, 0 vulnerabilities, 8/8 routes
prerendered, all six pages serving 200.

---

## Build & test

The root is an npm workspace, so `npm run build` builds the **web app** — that
is what Vercel calls. Contract tasks are namespaced under `contracts:`.

```sh
# contracts
forge build
forge test                                  # 147 tests
FOUNDRY_PROFILE=deep forge test             # 10k fuzz + 1k invariant runs

# fork tests — run the protocol against LIVE Robinhood Chain.
# They skip silently when the env var is unset, so the default suite stays hermetic.
ROBINHOOD_RPC_URL=https://rpc.mainnet.chain.robinhood.com \
  forge test --match-path 'test/foundry/fork/*' 
npm run contracts:coverage

# frontend (from the repo root — workspaces handle web/)
npm install
npm run dev
npm run build
npm run typecheck

# tooling
npm run verify:addresses                    # all external addresses, on-chain
npm run gen:abis                            # regenerate frontend ABIs
npm run smoke                               # post-deploy, read-only
```

## Risk

This protocol has **not been audited by a third party**. It has been reviewed
in depth before launch — see [`docs/AUDIT-FINDINGS.md`](docs/AUDIT-FINDINGS.md)
for what that review found and fixed, including several issues that would have
been fatal on mainnet — but internal review is not an audit.

RWAX is the junior tranche. It absorbs losses first if the equity basket falls,
and it is a thin, newly launched token. USDR targets par but does not guarantee
it: redemption pays pro-rata if collateral ever fails to cover the senior
supply. Size accordingly.

---

## License

BUSL-1.1
