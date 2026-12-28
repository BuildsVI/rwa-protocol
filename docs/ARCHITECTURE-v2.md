# Architecture v2 — RWA Protocol on Robinhood Chain

## 1. What the protocol is

A par-stable, two-tranche protocol:

- **Senior (USDR / sUSDR)** — a par-$1 unit backed by USDG and lending yield. Holders receive yield first, capped at the effective senior rate managed by `PegController`.
- **Junior (RWAX)** — an equity-like NAV token backed by a curated basket of tokenized equities held in `StockBasketAdapter`. Junior takes NAV volatility in exchange for upside via `JuniorATM` premium and buybacks funded by `StrategicReserve`.

The protocol is a *port*, not a fork, of the original ETHR protocol. The core changes vs. ETHR are:

| Piece | ETHR | RWA v2 |
|---|---|---|
| Base collateral | WETH | USDG (Paxos-issued, native on RH Chain) |
| Yield source | Aave WETH lending | Spark Savings USDG ERC-4626 vault (venue-agnostic adapter) |
| Junior backing | ETH beta | Curated tokenized-equity basket (AAPL/TSLA/NVDA/SPY/…) |
| Price feeds | ETH/USD | USDG/USD (24/7) + 9 equity feeds (24/5) |
| Circuit breaker | Depeg only | Depeg + equity market-hours freeze |
| Deployer | 6 sub-deployers | Direct from `script/Deploy.s.sol` (RH Chain enforces the standard 24KB cap) |

## 2. Tranche mechanics

### Senior — USDR / sUSDR

- `USDR` is minted 1:1 for USDG through `Issuer.mintUSDR()`. Redemption is symmetric.
- `sUSDR` is an ERC-4626 vault over USDR. Deposit USDR, receive shares that appreciate as `YieldDistributor.push()` mints new USDR to the vault and starts a linear vest.
- **JIT protection**: `sUSDR.totalAssets()` subtracts the currently-unvested portion of the last yield drop. A depositor cannot sandwich a `dropYield` call.
- **Cooldown mode**: `strictMode=true` disables standard 4626 withdraw; users must call `cooldown(shares)` (snapshots asset value) and `claim(ticketId)` after `cooldownPeriod`.

### Junior — RWAX

- Fixed initial supply seeded by factory.
- Additional supply only via `mintFromATM()` — only `JuniorATM` and a locked mint role can call.
- Junior NAV = (Treasury total value USD − USDR outstanding par) / RWAX supply.
- Staked RWAX (`sRWAX`) accrues USDG rewards via Synthetix-pattern `RWAXStaking`.

## 3. Yield path

```
Morpho USDG vault  ─►  Treasury.harvest()  ─►  YieldDistributor.push()  ─►  sUSDR
                                                    │
                                                    ▼ (if oracle unhealthy or cap zero)
                                                 Buffer
```

- `ERC4626Adapter` wraps any ERC-4626 vault whose `asset()` is USDG. At launch it points at **Spark Savings USDG** (`spUSDG`, `0xde770c84…4087`), the deepest live USDG vault on the chain. `totalAssets()` values the position through `convertToAssets`; withdrawals are clamped by `vault.maxWithdraw` to degrade to a partial fill instead of reverting on tight liquidity. The Treasury can run several adapters at once with independent weights, so the venue is a governance choice, not a hardcoded dependency.
- `YieldDistributor` normalizes USDG decimals (6 or 18) to 18-decimal USDR par via a `_fromUsd18()` helper. It calls `NAVOracle.assertHealthy()` inside a `try/catch`; any revert (depeg, junior underwater, equity feeds stale) sends yield to `Buffer` instead of sUSDR.
- `PegController` reads `oracle.usdrPegDeviationBps()` and Buffer carry to decide whether the effective yield to sUSDR should be raised (defend peg) or lowered (rebuild buffer). It never touches adapter returns; it only reshapes the split.

## 4. Circuit breaker

`NAVOracle.assertHealthy()` reverts in three cases:

1. **USDG depeg** — USDG/USD feed outside `[1 − usdgDeviationBps, 1 + usdgDeviationBps]` (default 100 bps, hard-capped 500 bps).
2. **Junior underwater** — RWAX redemption value < `redemptionBandBps` below par (default 500 bps, hard-capped 2000 bps).
3. **Equity feeds stale** — if `StockBasketAdapter` is loaded, `allFeedsOpen()` must return true. Any enabled equity feed whose last update is older than its configured heartbeat freezes the protocol.

Case (3) is how the protocol respects **market hours**: outside NYSE hours, all equity Chainlink feeds go stale (heartbeat ≈ 24h but no updates during closure), so `assertHealthy()` reverts and:
- `YieldDistributor.push()` spills to Buffer;
- `PegController` refuses to widen;
- `JuniorATM.mint()` refuses to price.

## 5. Governance and trust

- `governor` = multisig. All setters, adapter registration, feed updates, and cooldown/vesting parameters flow through governor.
- `guardian` = a subset of governor (or independent multisig) that can pause specific modules and call `LiquidityManager.emergencyRemoveLiquidity()` inside the launch window.
- **No proxy, no upgrade.** Every contract in this protocol is non-upgradeable. To ship a fix, deploy a new instance and migrate state via governance-queued proposals.
- **Immutable safety rails.** `StrategicReserve` execution delay, grace, and per-action cap are immutable. `LiquidityManager.mustLockBy` and `recoveryReceiver` are immutable.

## 6. Deployment

`script/Deploy.s.sol` deploys the core directly, one contract per transaction. A single monolithic factory was tried and rejected by the chain for exceeding EIP-170 (see AUDIT-FINDINGS C-5). Key sequence:

1. Deploy `RWAX(name, symbol, deployer, guardian)` — the deployer is temp governor.
2. Deploy `USDR(address(this), guardian)` — factory is temp governor.
3. Deploy `sUSDR`, `Buffer`, `Treasury`, `NAVOracle`.
4. Deploy `ERC4626Adapter` if `yieldVault != 0`. Deploy `StockBasketAdapter` if `deployStockBasket`.
5. Deploy `YieldDistributor`, `PegController`, `JuniorATM`, `FeeSplitter`.
6. Register modules on `USDR` whitelist (factory does this as temp governor).
7. Register adapters on `Treasury`.
8. Wire `NAVOracle.setStockBasketAdapter` if applicable.
9. `RWAX.seedInitialSupply(...); RWAX.finalize()`.
10. `RWAX.setGovernor(finalGovernor); USDR.setGovernor(finalGovernor)`.

After step 10 the deployer is powerless. All privileged operations belong to `finalGovernor`.

## 7. Fee flow

Uniswap V3 pool fees on RWAX/WETH accumulate in `LiquidityManager` (so fees arrive as RWAX and WETH, not USDG). `collectFees()` (permissionless) sweeps them to the `feeReceiver` (typically `FeeSplitter`). `FeeSplitter` then splits accumulated USDG into:

- `stakingDest` → `notifyRewardAmount()` on `RWAXStaking` (funds sRWAX USDG rewards)
- `opsDest` → operational multisig
- `reserveDest` → `StrategicReserve` (permanent capital)

All splits are immutable at construction. Any RWAX that lands in `FeeSplitter` (from e.g. an ATM overspill or manual routing) is sent unmodified to the reserve — the protocol never market-sells its own equity.

## 8. Junior ATM (mNAV mint)

`JuniorATM.mintFromUSDG(usdgIn, rwaxOutMax)` computes:

1. `usdrValue = usdgIn * usdg/usd` (converted to 18-dec par).
2. `navUsd = oracle.rwaxNAV()` (18-dec USD per RWAX).
3. `premiumBps` = current ATM premium (governor-set, may vary by mNAV band).
4. `rwaxOut = usdrValue / (navUsd * (1 + premiumBps/10000))`.
5. Caps `rwaxOut ≤ rwaxOutMax`.
6. Pulls USDG from user, routes premium share to reserve, remainder to Treasury.
7. Calls `RWAX.mintFromATM(user, rwaxOut)`.

Buyback path uses `IUniswapV3Router.exactInputSingle()` with a configurable pool fee tier (100 / 500 / 3000 / 10000). Both paths refuse to run when `NAVOracle.assertHealthy()` reverts.

## 9. Emergency

- **Launch window (≤ 7 days)**: `LiquidityManager.emergencyRemoveLiquidity()` can be invoked by `guardian` or owner; funds route to immutable `recoveryReceiver`.
- **After `mustLockBy`**: the emergency primitive is dead. The only way to touch the LP is `lockUntil` → wait → `recoverAfterUnlock`.
- **Post-lock**: neither owner nor guardian can remove liquidity; only after `lockedUntil` and via `recoverAfterUnlock`.
- **Rescue**: All contracts have a governor-only `rescue()` that refuses to touch protocol-critical tokens (staking token, in-period rewards, LP NFT).

## 10. Decimal handling

USDG on Robinhood Chain has 6 decimals (Paxos-issued stablecoin). USDR is 18 decimals (par unit). The protocol normalizes at every boundary:

- `Treasury._toUsd18(usdgAmount) = usdgAmount * 1e12` (if USDG is 6-dec).
- `YieldDistributor._fromUsd18(usdAmount) = usdAmount / 1e12` when paying USDG.
- `NAVOracle` always reports 18-dec USD values.
- `RWAXStaking` inherits USDG decimals in `rewardRate`; the internal `1e18` scaling constant in the Synthetix formula cancels out, so decimals are handled correctly regardless.

## 11. Known differences from ETHR

- No native ETH path anywhere. `Issuer.depositETH` is removed. `RWAXZapper.zapEth` is removed. Users must hold USDG (or bridge via peripheral rails).
- No `WETH.deposit()` unwrap logic.
- No Aave `aToken` interest accrual — Morpho ERC-4626 handles it via share-price growth.
- Circuit breaker adds equity-hour freeze that ETHR never had.
- Single-tx deploy replaces 6 sub-deployers thanks to RH Chain's 96KB code cap.
