# Base Asset Decision: USDG + Multi-Asset Zapper

## TL;DR

The protocol's canonical base asset is **USDG** (Global Dollar by Paxos). Users can enter with **any of USDG / USDC / USDT / WETH / ETH** through the `MultiAssetZapper`, which swaps to USDG on-the-fly via Uniswap V3 in a single transaction.

## Why USDG, on this chain

Robinhood Chain (chain ID 4663) launched with USDG as its native stablecoin. As of July 2026:

| Fact | Consequence |
|---|---|
| USDG is ~68% of stablecoin market cap on RH | Deepest liquidity for our redemptions |
| Robinhood's own Earn product runs on USDG via Morpho | Our `ERC4626Adapter` connects to a live, deep USDG vault (Spark Savings USDG) |
| USDC bridged to RH is auto-converted to USDG at the bridge | Most users already arrive with USDG |
| Chainlink is the exclusive oracle provider on RH with equity feeds live | Our `NAVOracle` + `StockBasketAdapter` have real data feeds |
| Tokenized equities (AAPL/TSLA/NVDA/MSFT/GOOGL/META/MSTR/SPY/QCOM) are native ERC-20s | Basket is composable, no wrapping needed |

Switching the base asset to USDT/USDC on this chain would:
- Break the Morpho vault integration (Steakhouse vault is USDG-only)
- Force users to swap USDG→USDC after bridging, which is counter to the platform flow
- Position the protocol as "foreign" to Robinhood Chain instead of native

## Why users won't notice

The perceived friction ("nobody has USDG") is real from the user's mental model, but the reality on RH is:

1. **Bridging any USDC to RH auto-delivers USDG.** Users don't need to know what USDG is — they bridge USDC and get spendable dollars.
2. **The Zapper accepts anything.** ETH, WETH, USDC, USDT, USDG. Same UX as any modern DeFi protocol.
3. **The frontend explains it once.** "USDG is Robinhood Chain's native dollar. Bridging any USDC gives you USDG automatically."

## Alternative considered: Ethereum mainnet with USDC

If we ever want to deploy on Ethereum mainnet (or Arbitrum One), USDC would be the correct base asset there. But we'd lose:
- The tokenized equity basket (RH stocks don't trade on Ethereum)
- The native Morpho USDG vault
- The 24/7 equity trading angle that differentiates the protocol

So **RH + USDG is the strategic bet**. Ethereum + USDC would be a different (safer, less differentiated) product.

## The MultiAssetZapper

`RWAXZapper.sol` was RWAX-only. We extend to a `USDRZapper` (senior side) that accepts:

- **USDG** — pass-through, straight to `Issuer.mintAndWrap()`
- **USDC** — Uniswap V3 swap USDC→USDG, then mint
- **USDT** — Uniswap V3 swap USDT→USDG, then mint
- **WETH** — Uniswap V3 swap WETH→USDG (single or multi-hop), then mint
- **ETH** (native) — wrap to WETH first, then swap path

Each path enforces `amountOutMinimum` for slippage. Governor configures the paths per token, same pattern as `StockBasketAdapter`.

## Post-decision checklist

- [x] Keep USDG as canonical base
- [x] Document decision (this file)
- [ ] Extend `RWAXZapper` or create `USDRZapper` with multi-asset entry
- [ ] Add path config to `addresses.js` per accepted input token
- [ ] Update `web/lib/addresses.ts` frontend types
- [ ] Update landing copy: "Deposit any asset — we route through USDG under the hood"
