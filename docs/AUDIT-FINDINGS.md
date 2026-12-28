# Pre-launch audit findings

Review conducted 2026-08-06/07 against the **live** Robinhood Chain mainnet
(chain 4663), not against the documentation. Every external dependency the
protocol relies on was read back off-chain rather than taken on trust.

That distinction produced most of what follows: the repository's assumptions
about the chain were largely wrong, and several of them were fatal.

All findings below are **fixed** unless marked otherwise.

---

## Critical

### C-1 · Uniswap router ABI mismatch made every protocol swap revert

`src/interfaces/external/IUniswapV3Router.sol` declared the Uniswap V3
**SwapRouter v1** struct shape, with a `uint256 deadline` between `recipient`
and `amountIn`. A comment asserted this was "omitted by SwapRouter02; harmless
when zero".

It is not harmless. The struct is ABI-encoded inline, so the extra field both
shifts every subsequent word *and* changes the function selector:

```
exactInputSingle((address,address,uint24,address,uint256,uint256,uint160))          = 0x04e45aaf   SwapRouter02
exactInputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))  = 0x414bf389   SwapRouter v1
```

Robinhood Chain deploys **SwapRouter02** at
`0xCaf681a66D020601342297493863E78C959E5cb2`. Its bytecode contains
`0x04e45aaf` and `0xb858183f`, and does **not** contain `0x414bf389` or
`0xc04b8d59`. Verified directly:

```
$ cast code --rpc-url … 0xcaf681a6… | grep -c 04e45aaf   → 1
$ cast code --rpc-url … 0xcaf681a6… | grep -c 414bf389   → 0
```

Every swap path in the protocol would have reverted on mainnet:
`JuniorATM.execute`, `StockBasketAdapter.swapIn` / `swapOut`,
`RWAXZapper.buyAndStake`, `USDRZapper.zapIn`. The junior tranche would have
been unable to issue, the basket unable to rebalance, and both zappers dead.

**Why the tests did not catch it.** `test/mocks/MockSwapRouter.sol` had been
written specifically to mirror the incorrect interface — its header comment
even explained that it included `deadline` "unlike the legacy
`MockUniswapV3Router`", which had the *correct* shape. Someone had noticed a
selector mismatch and resolved it by changing the mock to match the interface
rather than checking which one the chain actually implements. The suite then
validated the protocol against an ABI no deployed router has.

**Fix.** Interface corrected to the SwapRouter02 shape, `deadline` removed from
all six call sites, and `MockSwapRouter` changed to implement
`IUniswapV3Router` directly so it can no longer drift. `verify-addresses.js`
now asserts the selector shape in the deployed bytecode on every run.

### C-2 · The senior tranche had no yield source, on a false premise

*Found 2026-08-30, in a second review against the live chain.*

The first review concluded that no ERC-4626 USDG vault existed on Robinhood
Chain, left `MORPHO_USDG_VAULT` blank, and recorded `syrupUSDG` as "a live
ERC-4626 over USDG and a viable alternative".

Both statements were wrong, and together they would have launched a yield
protocol with no yield.

**syrupUSDG is not a vault on this chain.** `name()`, `symbol()`, `decimals()`
and `totalSupply()` answer, which is presumably how it was mistaken for one.
Every actual ERC-4626 call reverts:

```
cast call 0x40858070…74f7 "asset()(address)"        → execution reverted
cast call 0x40858070…74f7 "totalAssets()(uint256)"  → execution reverted
cast call 0x40858070…74f7 "convertToAssets(uint256)(uint256)" 1000000 → reverted
```

Enabling it would have reverted in the `ERC4626Adapter` constructor — a loud
failure, but only at deploy time.

**A real vault does exist, and it is large.** Ranking USDG holders on chain
finds Morpho Blue at the top (~44M USDG — Robinhood Earn runs on it), and,
third, an `ERC1967Proxy` that is a genuine ERC-4626:

| | |
|---|---|
| Contract | Spark Savings USDG (`spUSDG`) |
| Address | `0xde770c84FE66E063336b31737cFE9790f18c4087` |
| `asset()` | USDG ✓ |
| `totalAssets()` | ~36.4M USDG |
| `maxDeposit()` | ~463M USDG |
| Share price | 1.006530 and rising — ~4% APY implied since chain launch |

Morpho Blue itself is deployed but is not an ERC-4626, and Morpho's own API
indexes no MetaMorpho vault for chain 4663, so the adapter does not point at it.

**Fix.** `MorphoAdapter` renamed to `ERC4626Adapter` — the code was never
Morpho-specific, it only ever touched the ERC-4626 surface, and the name was
what made a whole yield venue look unavailable. It now points at `spUSDG` by
default via `YIELD_VAULT_ADDRESS`.

Verification is no longer by inspection:

- `test/foundry/fork/YieldVaultFork.t.sol` forks mainnet and round-trips 25,000
  real USDG through the live vault — deposit, value, withdraw — and separately
  asserts that `syrupUSDG` still is *not* an ERC-4626, so this note cannot go
  stale silently.
- `verify-addresses.js` checks `asset()`, `totalAssets()` and share price on
  every run, and fails the launch if the venue is missing or has broken par.

### C-5 · The deployer contract was too large for the chain to accept

*Found 2026-08-31, by rehearsing the launch on a mainnet fork.*

`ProtocolFactory` deployed and wired the entire core in one transaction. It
compiled to a **112,269-byte runtime**, and Robinhood Chain enforces the
standard EIP-170 limit. Asked directly, the chain says so:

```
eth_estimateGas { data: <ProtocolFactory initcode> }
  -> {"code":-32000,"message":"max code size exceeded"}
```

The largest contracts already live on the chain are ~24.5KB (Uniswap's
NonfungiblePositionManager at 24,384 and SwapRouter02 at 24,497). A comment in
`foundry.toml` asserting a "96KB per-contract cap" was simply wrong, and
nothing ever checked it — the launch would have failed on its first broadcast.

**Fix.** `ProtocolFactory` deleted. `Deploy.s.sol` now constructs the core
directly, in the same order, with the deployer holding governor for the
duration and handing it over at the end. Every contract is comfortably inside
EIP-170, each is its own transaction (so a failure is recoverable instead of
losing the batch), and one contract left the trust surface entirely.
`TestBase.sol` mirrors the same sequence, so the suite tests what ships.

### C-6 · Three separate faults would each have stopped the launch mid-flight

*All found in the same fork rehearsal, all invisible to unit tests.*

1. **The deploy record could not be written.** `foundry.toml` granted
   filesystem `read` only. `Deploy.s.sol` broadcasts 21 contracts and *then*
   calls `vm.writeFile` — so the real launch would have spent the gas, created
   everything, and died before saving a single address. Recovery would have
   meant scraping console logs. Fixed by granting read-write on `deployments/`.

2. **Nobody wrapped the ETH.** The pool's quote side is WETH and the deployer
   funds the launch in native ETH, so `BootstrapLP` reverted with
   "transfer amount exceeds balance" — *after* creating the pool. It now wraps
   exactly the shortfall itself.

3. **The seed could never satisfy its own slippage guard.** The mint's
   `amountMin` values were derived from the *desired* amounts, which asks
   Uniswap to consume ~99% of both sides. A tick-aligned concentrated range
   consumes all of one token and only part of the other — with the launch
   defaults, 100% of the RWAX and 82.08% of the WETH — so the seed reverted
   with "Price slippage check" every time. `ticks.js` now computes the expected
   split and `BootstrapLP` derives the guards from that.

A fourth, cosmetic but launch-stopping on a Spanish-locale machine: `launch.sh`
formatted numbers with `printf "%.6f"`, producing `1,500000`, which every
downstream `awk` comparison failed to parse — the script refused to start,
claiming a funded wallet was empty. It now forces `LC_ALL=C`.

**None of these are contract bugs**, which is exactly why unit tests were
silent on all four. They were found by running the launch end to end against a
fork of the live chain, which is now the standard before touching mainnet.

### C-3 · The launch pool was denominated in an asset nobody trades

*Found 2026-08-30, in the same second review.*

The protocol was configured to launch a RWAX/**USDG** pool, on the reasoning
recorded in M-4: USDG is the accounting unit, so a USDG pair keeps every
protocol swap single-hop. That reasoning was sound in isolation and wrong in
context, because it never asked what the chain's users actually hold.

**Measured.** 5,620 of the chain's 39,931 Uniswap V2 pairs were sampled and
their counterparties read directly:

| Counterparty | Share of pairs |
|---|---|
| WETH | **49.4%** |
| VIRTUAL | ~49% |
| **USDG** | **0.6%** (34 of 5,620) |

USDG is not a trading asset on Robinhood Chain. It is a yield asset — Robinhood
Earn pays on it and Morpho holds 44M of it — but essentially no pool quotes it.
A RWAX/USDG pool would have been unreachable to a buyer arriving from a bot, an
aggregator or a chart, all of which price in ETH. The token would have been
listed and untradeable.

The same holds inside the basket: SPY/WETH holds ~$259k against ~$43k in
SPY/USDG.

**Fix.** The launch pool is **RWAX/WETH**, and every user-facing entry and exit
is denominated in the chain's native ETH:

| Flow | Path |
|---|---|
| Buy RWAX | ETH → WETH → RWAX (one hop) |
| Sell RWAX | RWAX → WETH → ETH |
| Mint USDR / sUSDR | ETH → WETH → USDG → USDR |
| Redeem to ETH | USDR → USDG → WETH → ETH |

USDG remains a first-class alternative for anyone who holds it, and remains the
accounting unit internally — users simply never have to acquire it.

What this costs, and how each cost is paid:

- *RWAX no longer prices directly in USDG.* `UniswapV3TwapProvider` gained
  two-hop routing (`setRouteVia`) and composes RWAX/WETH with the WETH/USDG
  pool. Both hops carry their own spot-vs-TWAP guard.
- *A composed price could have used Chainlink ETH/USD instead.* It deliberately
  does not: that feed is deviation-triggered and was **5.8 hours stale** when
  measured, which would inject unbounded error into the ATM premium. Two
  continuously-arbitraged pools are the sounder input.
- *Protocol swaps are no longer single-hop.* `JuniorATM` already supported a
  configurable multi-hop `swapPath`; `Configure.s.sol` now sets every route the
  topology implies, and `smoke.js` fails if any is left unset.

**Verified on a mainnet fork** (`test/foundry/fork/`):

- the chain's gas token is ether and its WETH is a genuine WETH9 that
  round-trips it;
- 1 ETH → 2,456 USDG through the bridge, matching Chainlink to the dollar;
- **5 ETH costs 1 basis point** of slippage — the bridge is effectively free;
- ETH → USDG → ETH returns 0.9998 ETH, i.e. only the two 0.01% fees;
- the two-hop price composition agrees with reality: NVDA prices at **$218.99**
  via WETH against **$219.10** on its direct USDG pool and **$218.16** on
  Chainlink.

### C-4 · Three basket legs were routed through their shallowest pool

*Found 2026-08-30.*

Pool depths in `script/addresses.js` had been measured one fee tier at a time
rather than across all four, so three of the nine basket legs were pointed at a
far shallower venue than the best one available:

| Leg | Was | Depth | Now | Depth |
|---|---|---|---|---|
| SPY | 0.30% | $14k | 0.05%, **via WETH** | $259k |
| GOOGL | 0.30% | $8k | 0.05% | $46k |
| SLV | 1.00% | $7.5k | 0.30% | $68k |

Nothing was broken, but every rebalance through those legs would have paid for
it in slippage. **Fix.** All nine re-measured across all four tiers against both
USDG and WETH; `Configure.s.sol` builds paths from the winner, routing SPY
through WETH. SGOV remains genuinely thin (~$7k) — that is the market, not a
misconfiguration, and its rebalances must stay small.

---

## High

### H-1 · sUSDR cooldown tickets were not excluded from `totalAssets()`

`cooldown()` burned the user's shares and recorded the underlying USDR against
a ticket, but left that USDR inside `totalAssets()`.

Two consequences:

1. **Share price inflation.** Burning shares without removing the corresponding
   assets raises the price per share for everyone still in the vault, until the
   ticket is claimed and it drops back. Anyone depositing in that window buys in
   at an inflated price; anyone exiting extracts value from the queued user.
2. **Ticket assets were drainable.** In non-strict mode, `redeem()` pays out of
   the same balance. Enough redemptions after a large cooldown and `claim()`
   reverts for insufficient balance — the queued user's principal, gone to
   whoever exited first.

**Fix.** Added `reservedForTickets`, incremented on `cooldown()`, decremented on
`claim()`, and subtracted in `totalAssets()` alongside unvested yield.

### H-2 · Buffer capital was permanently locked

`Buffer.drain()` is `onlyDistributor`. `YieldDistributor` never called it —
only `topUp()`. Nothing anywhere in `src/` called `drain`.

So the Buffer was a one-way sink. USDG spilled into it whenever a breaker
tripped or the dividend cap was hit could never come back out, by anyone,
including governance. `PegController` read `monthsOfCoverX100()` to grant yield
headroom based on a reserve that structurally could not be spent.

**Fix.** Added `YieldDistributor.drawFromBuffer()`: governor-gated, asserts the
circuit breaker is clear, respects the rolling dividend cap, and routes through
the same `_mintUsdrAndDrop` accounting as a normal harvest. The Buffer is now
the two-way smoothing reserve the architecture describes.

### H-3 · The mNAV and peg engines were inert — no `IPriceProvider` existed

`NAVOracle.rwaxUsd()` falls back to `rwaxNAV()` when `rwaxProvider` is unset,
and `usdrUsd()` falls back to a hardcoded `WAD`. No implementation of
`IPriceProvider` existed anywhere in the repository — only the interface.

With those fallbacks:

- `rwaxPremiumBps()` computes `(price − nav) / nav` where `price == nav`, so it
  is **exactly 0, always**. `JuniorATM.execute()` requires
  `premium >= premiumThresholdBps` (500 by default) and therefore **always
  reverts `PremiumTooLow`**. The entire mNAV issuance engine — the mechanism the
  junior tranche's value accrual depends on — could never fire.
- `usdrPegDeviationBps()` is likewise always 0, so `PegController.poke()` never
  crosses either hysteresis band and never moves a lever.

The protocol would have launched with its two headline mechanisms silently
disabled, showing plausible-looking zeros rather than failing loudly.

**Fix.** Added `UniswapV3TwapProvider`: 30-minute arithmetic-mean-tick TWAP over
the RWAX/USDG pool via `pool.observe()`, with

- a minimum observation-cardinality check, so it cannot silently read a shorter
  window than configured;
- a spot-vs-TWAP deviation guard (default 10%) that refuses to price during an
  in-progress manipulation rather than averaging a poisoned tick in;
- the USDG/USD Chainlink feed applied on top, so a USDG depeg propagates into
  the RWAX price instead of being assumed away by treating USDG as exactly $1.

`Configure.s.sol` raises the pool's observation cardinality and registers the
provider; `smoke.js` warns loudly if `NAVOracle.rwaxProvider` is still unset,
and the Junior page renders the premium as unavailable rather than "+0.00%".

### H-4 · Deploy left the protocol unusable in two ways

Both were documented as prose in a runbook and performed by no script.

1. **`USDR.mint()` is whitelist-gated.** Neither `Issuer` nor `USDRZapper` was
   whitelisted. Every senior entry point — the entire deposit flow — would have
   reverted `NotWhitelisted` for every user.
2. **`RWAXStaking.distributor` pointed at the governor.**
   `FeeSplitter.distribute()` calls `staking.notifyRewardAmount()`, which is
   distributor-gated. It would have reverted `NotDistributor` on every call,
   forever, and LP fees would never have reached stakers.

Additionally `USDRZapper.sol` existed in `src/` but was deployed by no script at
all.

**Fix.** `Deploy.s.sol` now performs both wirings in the deploy transaction when
the deployer is the governor (and prints the exact calls for a multisig when it
is not), deploys `USDRZapper`, and asserts the results afterwards rather than
assuming the broadcast succeeded. `smoke.js` checks both as hard failures.

---

## Medium

### M-1 · Every external address was a zero-address placeholder

`script/addresses.js` shipped 40+ `0x000…000` entries marked TBD, and the RPC
and explorer hostnames (`https://rpc.robinhood.chain`,
`https://explorer.robinhood.chain`) were plausible-looking but do not resolve.
The frontend could never have connected.

**Fix.** All addresses discovered and verified on-chain: USDG, WETH, the full
Uniswap V3 deployment, 20 Chainlink feeds, the 9 basket tokens, and the existing
`<STOCK>/USDG` pools with their deepest fee tiers. Real endpoints throughout.
`script/verify-addresses.js` re-checks all 45 before any deploy.

### M-2 · Copycat token substitution risk

Robinhood Chain hosts unrelated tokens with identical symbols to the basket
assets — a search for `MSTR` returns four different contracts, and there are
`loxMSFT`, `loxGOOGL`, `loxAMZN` lookalikes. Registering one of those into the
`StockBasketAdapter` would put worthless tokens into the NAV.

**Fix.** `verify-addresses.js` asserts `name()` carries the `Robinhood` issuer
marker in addition to matching `symbol()` and `decimals()`.

### M-3 · `StockBasketAdapter` heartbeat ceiling too low to be configurable

`registerStock` rejected any heartbeat above 6 hours. Robinhood Chain's
Chainlink feeds publish with an 86400s heartbeat plus deviation triggers, so
there was no way to express "do not freeze the protocol on this feed" for a
24/7 asset.

**Fix.** Ceiling raised to 48h. Launch default is 45 minutes, which keeps the
intended market-hours freeze for equities.

### M-4 · ~~Launch topology required a multi-hop patch~~ — REVERSED, see C-3

This finding moved the launch pool from RWAX/WETH to RWAX/USDG, to keep protocol
swaps single-hop. The trade it made was real but it was measured on the wrong
axis: it compared routing complexity and never checked what the chain's users
hold. They hold ETH — USDG is the counterparty on 0.6% of pools.

**C-3 reverses this.** The launch pool is RWAX/WETH again, and the multi-hop
support this finding called unnecessary is exactly what the protocol now uses.
The one part worth keeping: the WETH/USDG 0.01% pool is deep (~1,224 WETH /
~4.04M USDG) and a 5 ETH swap through it costs 1 basis point, which is what
makes routing every user through it viable.

---

## Low / informational

### L-1 · The equity pools already exist — no bootstrap needed

The launch plan assumed stock liquidity had to be created. All nine
`<STOCK>/USDG` Uniswap V3 pools are already live with real depth:

| Pair | Best tier | USDG depth |
|---|---|---|
| NVDA | 0.05% | ~554k |
| SLV | 1.00% | ~161k |
| SPY | 0.30% | ~119k |
| AAPL | 0.30% | ~99k |
| QQQ | 0.30% | ~81k |
| TSLA | 0.30% | ~76k |
| MSFT | 0.30% | ~25k |
| GOOGL | 0.30% | ~24k |
| SGOV | 0.30% | ~9k |

Recorded in `script/addresses.js` and baked into `Configure.s.sol`'s swap paths.
**MSFT, GOOGL and SGOV are thin** — a rebalance above roughly $5k will take real
slippage. Size accordingly; this is an operational constraint, not a bug.

### L-2 · Broken toolchain

`lib/` contained a partial checkout with OpenZeppelin nested under `oz-tmp/` and
forge-std reduced to a bare `.git` directory. Nothing compiled. Reinstalled at
pinned versions (forge-std v1.9.6, OZ v5.0.2).

### L-3 · Test suite hygiene

`test/unit/` duplicated `test/foundry/unit/`. One staking test asserted 10-wei
precision against Synthetix rate truncation, which is inherent (`rewardRate =
amount / duration` drops the remainder, worst case `duration` units — about
$0.60 on a $7,000 stream in 6-decimal USDG). Consolidated the directories and
rewrote the assertion around the invariant that matters: the contract must never
pay out more than was notified.

### L-4 · Frontend / contract drift had no guard

ABIs were hand-maintained. Nothing would have caught a renamed function until a
user clicked the button.

**Fix.** `script/gen-abis.js` extracts ABIs from forge's compiled artifacts
against an explicit per-contract allowlist and **fails the build** if a listed
member no longer exists. Current run: 18 contracts, 0 missing members.

### L-5 · Frontend security and correctness

- Next.js 14.2.5 carried unpatched HIGH advisories across the whole 14.x line;
  migrated to 15.5.23 + React 19.
- Reads were not gated on whether the protocol is deployed, so the UI would have
  rendered a confident `$0.00` everywhere against zero addresses. Now `undefined`
  (not loaded) and `0n` (loaded, zero) render differently, and a pre-launch
  banner states plainly that contracts are not live.
- Amounts are `bigint` end to end; the MAX button copies the exact balance
  string rather than round-tripping through a float.

---

## Not fixed — accepted or deferred

| | |
|---|---|
| **~~No Morpho vault~~ — superseded, see C-2 below** | This row said no USDG vault could be found and proposed `syrupUSDG` as the alternative. Both halves were wrong. Corrected in C-2. |
| **`StrategicReserve` / `FeeSplitter` governance is immutable** | Both fix their governor and destinations at construction. Rotating to a Safe later requires a redeploy. Deliberate; flagged in `.env.launch.example` so the decision is made before launch rather than after. |
| **No USDR secondary pool, `usdrProvider` left unset** | Deliberate, and revisited on 2026-08-30. USDR is minted and redeemed **at par** through `Issuer`, which is always open — that primary market is strictly better than a thin pool, so no pool is needed for the protocol to work. Seeding one at launch would be actively harmful: a shallow book would print a fake depeg, `PegController` would read it through `usdrProvider`, and the protocol would burn real yield defending par against a few hundred dollars of noise. `NAVOracle` falls back to par, which is correct while none trades. Revisit once organic USDR supply justifies a book worth trusting. |
| **No third-party audit** | Stated plainly in the README and in the app's own docs page. |
