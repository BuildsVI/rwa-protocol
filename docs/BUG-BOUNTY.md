# Bug Bounty Program — RWA Protocol

## TL;DR

Launch on **Immunefi** with a graduated pool starting at **$50k total** (self-funded from junior treasury). Scale up to **$250k–$500k** as TVL crosses $10M. Severities follow Immunefi's standard [Vulnerability Severity Classification System v2.3](https://immunefi.com/immunefi-vulnerability-severity-classification-system-v2-3/).

Not doing an audit *and* a bug bounty is malpractice for a DeFi protocol holding user funds. The bounty is the second line of defense; the audit is the first.

## Why Immunefi (and not Code4rena / Sherlock)

|                  | Immunefi                                | Code4rena                    | Sherlock                     |
|------------------|-----------------------------------------|------------------------------|------------------------------|
| Model            | Continuous, single-recipient payout     | Time-boxed contest           | Time-boxed contest + insurance|
| Best for         | Live production protocol                | Pre-launch audit             | Pre-launch audit + coverage  |
| Coverage         | Ongoing forever                          | 1–4 week window              | 1–2 week window              |
| Payout timing    | On disclosure + fix                     | End of contest               | End of contest               |
| Our fit          | ✅ Yes — after mainnet deploy            | Optional pre-launch          | Optional pre-launch          |

Recommendation: run one Code4rena contest (~$50k) 2–4 weeks BEFORE mainnet, then transition to Immunefi continuous bounty at launch.

## Scope

### In-scope contracts (Solidity, all in `src/`)

Core:

- `core/USDR.sol`
- `core/sUSDR.sol`
- `core/RWAX.sol`
- `core/Treasury.sol`

Engine:

- `engine/YieldDistributor.sol`
- `engine/PegController.sol`
- `engine/JuniorATM.sol`

Support:

- `support/NAVOracle.sol`
- `support/Buffer.sol`
- `support/adapters/ERC4626Adapter.sol`
- `support/adapters/StockBasketAdapter.sol`

Periphery:

- `periphery/Issuer.sol`
- `periphery/USDRZapper.sol`
- `periphery/RWAXZapper.sol`
- `periphery/RWAXStaking.sol`
- `periphery/FeeSplitter.sol`
- `periphery/LiquidityManager.sol`

Factory:

- `treasury/StrategicReserve.sol`

### Out-of-scope

- Anything in `test/`, `script/`, `web/`
- The Uniswap V3 router (external protocol)
- The Morpho MetaMorpho vault (external protocol)
- The Chainlink feeds (external oracle)
- Gas optimization
- Denial-of-service via griefing that costs the attacker >$100k to sustain and doesn't produce a lasting impact
- Front-running / MEV that is bounded by explicit slippage guards (that's caller responsibility)
- Issues already noted in publicly-available audit reports

## Severity table

Following Immunefi's v2.3 classification, mapped to concrete USDG amounts:

| Severity  | Immunefi definition                                                      | Bounty (initial pool $50k) | Bounty (scaled pool $500k) |
|-----------|--------------------------------------------------------------------------|----------------------------|----------------------------|
| Critical  | Direct theft of user funds ≥ 10% of TVL, permanent freeze of funds       | $10k – $50k                | $100k – $500k              |
| High      | Direct theft of user funds < 10% TVL, temporary freeze of funds > 24h    | $5k – $10k                 | $25k – $100k               |
| Medium    | Griefing, deferred loss of user funds ≤ 1% TVL                            | $1k – $5k                  | $5k – $25k                 |
| Low       | Contract fails to deliver promised returns but no direct funds loss      | $500 – $1k                 | $1k – $5k                  |
| Informational | Best-practice violation, no economic impact                          | Recognition (no payout)    | Recognition (no payout)    |

Payouts scale with TVL: cap = min(pool, 10% of TVL-at-risk in the affected contract).

## Specific attack classes we especially want to hear about

- **Peg break exploits**: any path that lets USDR trade sustainably above / below the redemption band without triggering PegController defenses.
- **Cross-tranche capture**: junior stealing from senior collateral, or senior siphoning junior mNAV.
- **Oracle manipulation**: any way to satisfy `assertHealthy()` while USDG has actually depegged or a stock feed is stale.
- **JuniorATM subsidy drain**: getting the ATM to mint fresh RWAX without a real premium (spoofed NAV / spoofed premium).
- **Cooldown circumvention**: exiting `sUSDR` faster than `cooldownPeriod` while still capturing yield drops.
- **Reentrancy in USDR mint/redeem or Treasury.pull/harvest** — even though we use `ReentrancyGuard`, prove a callback path we missed.
- **Governance escape**: any post-finalize path to re-register a module, mint RWAX without going through JuniorATM, or hijack `rwax.governor()`.
- **Precision / decimals abuse**: 6-dec USDG × 18-dec USDR conversion errors that leak value on repeat mint/redeem.
- **Buffer drain**: draining Buffer.reserve without going through `YieldDistributor.drain()`.
- **StockBasketAdapter rebalance abuse**: causing the basket to be sold below fair value via manipulated pool state.

## Response SLA

- Acknowledge report within **24 h**.
- Initial severity assessment within **72 h**.
- Fix + payout target within **14 days** for Critical, 30 days otherwise.
- Public disclosure: 60 days after fix + payout, unless researcher and team agree to disclose sooner (or the issue is patched publicly).

## Proof-of-concept requirements

For any Medium+ report we require:

1. A Foundry test file that reproduces the exploit against `test/foundry/TestBase.sol` (the same fixture used by the internal test suite).
2. A `README.md` explaining the invariant broken, the amount extractable, and the assumed attacker capabilities (starting capital, permissions).
3. Any relevant chain state / fork block (if using mainnet fork).

## Payment terms

- Paid in USDG on Robinhood Chain (or USDC on Arbitrum if researcher prefers).
- KYC required only for payouts ≥ $50k, per Immunefi standard.
- No payouts to sanctioned addresses (OFAC list check).

## Cost estimate for the first year

| Item                        | Cost                            |
|-----------------------------|---------------------------------|
| Immunefi listing fee        | 10% of paid bounties (post-hoc) |
| Initial pool commitment     | $50k (locked in a StrategicReserve subaccount) |
| Code4rena pre-launch (optional) | $50k contest pot           |
| Legal review of bounty terms | ~$3k                           |
| **Total starting budget**   | **$50k–$105k first year**       |

The bounty pool is a live liability — it does NOT need to be pre-funded in escrow, but it MUST be committed to via a signed program page on Immunefi. We reserve the right to reject reports for issues already fixed, out-of-scope, or already reported.

## Post-audit checklist before opening the bounty

- [ ] Full unit test coverage ≥ 90% for in-scope contracts (`forge coverage --report summary`)
- [ ] `slither src/` clean or every finding documented
- [ ] `forge test --profile deep` (fuzz 10k, invariant 1k / depth 128) passes
- [ ] One competitive audit contest completed (Code4rena or Sherlock)
- [ ] Findings from the contest fully addressed and re-tested
- [ ] `docs/BUG-BOUNTY.md` (this file) reviewed by legal
- [ ] Immunefi listing draft submitted for review

## Contact

- Program page: (to be filled after Immunefi listing)
- Security email: security@rwa-protocol.io (rotate after launch)
- PGP key: (publish after launch)
