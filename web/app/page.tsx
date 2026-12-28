"use client";

import Link from "next/link";
import { useProtocolStats, useBasket, USDG_DECIMALS } from "@/lib/protocol";
import { StockLogo } from "@/components/StockLogo";
import {
  Eyebrow, SectionHead, Stat, StatRow, BigStat, DotItem,
  MarketDot, useMarketHours, PreLaunchNotice
} from "@/components/ui";
import { fmtUsd, fmtBps, fmtMonths, fmtNumber } from "@/lib/format";

export default function Overview() {
  const s = useProtocolStats();
  const basket = useBasket();
  const clientOpen = useMarketHours();
  // Prefer the chain's answer (real feed staleness) over the clock heuristic.
  const marketOpen = s.equityMarketOpen ?? clientOpen;

  const navPerRwax = s.rwaxNav;
  const apr = s.targetDividendBps;

  return (
    <>
      <PreLaunchNotice />

      <div className="container-page animate-fade">
        {/* ---- Hero ---------------------------------------------------- */}
        <section className="grid items-center gap-10 pb-12 pt-14 lg:grid-cols-[1.08fr_.92fr] lg:gap-14 lg:pb-14 lg:pt-[72px]">
          <div>
            <h1 className="h-display text-balance text-[44px] leading-[1.04] sm:text-[56px] lg:text-[64px] lg:leading-[1.02]">
              A dollar that <em className="italic text-brand-text">earns</em>.
              <br className="hidden sm:block" /> Equities that{" "}
              <em className="italic text-brand-text">compound</em>.
            </h1>
            <p className="mt-6 max-w-[520px] text-[17px] leading-[1.62] text-body-muted sm:text-[18px]">
              USDR is a par-stable dollar backed by USDG and lending yield. RWAX gives you
              exposure to a curated basket of tokenized equities. Two tranches, one protocol,
              built natively on Robinhood Chain.
            </p>
            <div className="mt-8 flex flex-wrap gap-3">
              <Link href="/senior" className="btn-primary">Start earning</Link>
              <Link href="/docs" className="btn-secondary">Read whitepaper</Link>
            </div>
          </div>

          <div className="relative overflow-hidden rounded-hero border border-brand-border bg-hero-card p-8 sm:p-9">
            <span
              className="pointer-events-none absolute -right-10 -top-10 h-[180px] w-[180px] rounded-full bg-brand-blob"
              aria-hidden="true"
            />
            <div className="relative">
              <div className="mb-6 flex items-center justify-between gap-3">
                <span className="eyebrow-green">Senior tranche</span>
                <MarketDot open={marketOpen} />
              </div>
              <h2 className="h-display mb-7 text-[28px] leading-[1.12] sm:text-[34px]">
                A dollar you can redeem at par, any time.
              </h2>
              <div className="flex flex-wrap gap-10 sm:gap-12">
                <BigStat
                  label="USDR peg"
                  value={fmtUsd(s.redemptionValue, 18, { digits: 2 })}
                  suffix="par"
                  loading={s.loading}
                />
                <BigStat
                  label="sUSDR APR"
                  value={fmtBps(apr)}
                  accent
                  loading={s.loading}
                />
              </div>
            </div>
          </div>
        </section>

        {/* ---- Stat row ------------------------------------------------ */}
        <section className="mb-16 lg:mb-[72px]">
          <StatRow>
            <Stat
              label="Total value locked"
              value={fmtUsd(s.tvlUsd18, 18, { compact: true })}
              hint="across both tranches"
              loading={s.loading}
            />
            <Stat
              label="USDR outstanding"
              value={fmtUsd(s.usdrSupply, 18, { compact: true })}
              hint="senior supply"
              loading={s.loading}
            />
            <Stat
              label="RWAX NAV"
              value={fmtUsd(navPerRwax, 18)}
              hint="per token"
              loading={s.loading}
            />
            <Stat
              label="Buffer cover"
              value={fmtMonths(s.bufferMonthsX100)}
              hint={`target ${s.bufferTargetMonths ?? 12} mo`}
              loading={s.loading}
            />
          </StatRow>
        </section>

        {/* ---- Two tranches -------------------------------------------- */}
        <section className="mb-16 lg:mb-[72px]">
          <SectionHead
            eyebrow="The shape of this thing"
            title="Two tranches, one honest waterfall."
            className="mb-8"
          />
          <div className="grid gap-[18px] lg:grid-cols-2">
            <article className="card-green p-7 sm:p-[34px]">
              <div className="mb-[18px] flex flex-wrap gap-2.5">
                <span className="pill border-transparent bg-brand text-on-brand">SENIOR</span>
                <span className="pill border-brand-border-strong text-body-muted">USDR + sUSDR</span>
              </div>
              <h3 className="h-display mb-3 text-[24px] sm:text-[27px]">
                A par-stable dollar, redeemable at any time.
              </h3>
              <p className="mb-7 text-[15px] leading-[1.62] text-body-green">
                Mint USDR 1:1 against USDG collateral. Wrap into sUSDR to earn lending-vault
                yield through linear, JIT-resistant vesting. Redeem 1:1 whenever the protocol
                is healthy.
              </p>
              <div className="rule-green mb-7 flex gap-10 pt-6">
                <BigStat
                  label="Par"
                  value={fmtUsd(s.redemptionValue, 18, { digits: 2 })}
                  loading={s.loading}
                />
                <BigStat label="Effective APR" value={fmtBps(apr)} accent loading={s.loading} />
              </div>
              <Link href="/senior" className="btn-block">Deposit &amp; earn</Link>
            </article>

            <article className="card p-7 sm:p-[34px]">
              <div className="mb-[18px] flex flex-wrap gap-2.5">
                <span className="pill border-border-strong text-ink">JUNIOR</span>
                <span className="pill border-border-input text-body-muted">RWAX</span>
              </div>
              <h3 className="h-display mb-3 text-[24px] sm:text-[27px]">
                The equity claim on a tokenized basket.
              </h3>
              <p className="mb-7 text-[15px] leading-[1.62] text-body-muted">
                An equity-like NAV token backed by a curated basket of tokenized stocks. RWAX
                absorbs NAV volatility in exchange for upside via ATM issuance premium and
                staking rewards.
              </p>
              <div className="mb-7 flex gap-10 border-t border-divider pt-6">
                <BigStat label="NAV / token" value={fmtUsd(navPerRwax, 18)} loading={s.loading} />
                <BigStat
                  label="RWAX supply"
                  value={fmtNumber(s.rwaxSupply, 18, 0)}
                  loading={s.loading}
                />
              </div>
              <Link href="/junior" className="btn-ink w-full">Buy RWAX</Link>
            </article>
          </div>
        </section>

        {/* ---- How it works -------------------------------------------- */}
        <section className="mb-16 lg:mb-[72px]">
          <SectionHead
            eyebrow="In plain English"
            title="How the whole protocol works."
            lede="Every dollar that enters has a job. Stable dollars come in, get put to work, and the value splits between safety and growth. The safe side gets paid first; everything left over belongs to RWAX."
            className="mb-11"
          />

          <div className="mb-5 grid gap-[18px] md:grid-cols-3">
            {[
              ["1", "You put dollars in", "You deposit USDG, a regulated digital dollar. The protocol holds it as collateral, always backed 1:1."],
              ["2", "The money earns", "Those dollars are lent out and invested in a basket of tokenized stocks like Apple, Nvidia and the S&P 500. Both throw off profit."],
              ["3", "The profit is split", "USDR savers get a steady yield first. Everything left over, the upside, belongs to RWAX holders."]
            ].map(([n, title, body]) => (
              <div key={n} className="rounded-step border border-border bg-surface p-7 sm:p-[30px]">
                <span className="mb-[18px] flex h-10 w-10 items-center justify-center rounded-chip bg-brand-tint font-display text-[22px] text-brand-text">
                  {n}
                </span>
                <h3 className="h-display mb-2.5 text-[22px]">{title}</h3>
                <p className="text-[14.5px] leading-[1.62] text-body-muted">{body}</p>
              </div>
            ))}
          </div>

          {/* Waterfall */}
          <div className="mb-11 rounded-card border border-border bg-surface p-7 sm:p-9">
            <Eyebrow className="mb-6 tracking-eyebrow">The value waterfall</Eyebrow>
            <div className="grid items-center gap-4 lg:grid-cols-[1fr_auto_1fr_auto_1fr]">
              <Box title="USDG in" sub="Collateral deposited" />
              <Arrow />
              <Box title="Put to work" sub="Lending + stock basket" green />
              <Arrow />
              <div className="flex flex-col gap-2.5">
                <SplitRow title="USDR yield" sub="Paid first, capped" pill="1st" />
                <SplitRow title="RWAX upside" sub="Everything left over" pill="rest" green />
              </div>
            </div>
          </div>

          {/* Seats */}
          <div className="grid gap-[18px] lg:grid-cols-2">
            <div className="card p-8 sm:p-9">
              <span className="inline-block rounded-pill bg-canvas px-3 py-1.5 font-mono text-[11px] uppercase tracking-eyebrow-tight text-muted-green">
                The safe seat · USDR
              </span>
              <h3 className="h-display mb-3 mt-4 text-[24px] sm:text-[26px]">
                Want it boring and stable?
              </h3>
              <p className="text-[15px] leading-[1.62] text-body-muted">
                Hold <strong className="font-semibold text-ink">USDR</strong> and wrap it into{" "}
                <strong className="font-semibold text-ink">sUSDR</strong>. It stays worth $1, you
                get paid first from all the profit the protocol makes, and you can cash out at par
                whenever things are healthy. Think of it as a high-yield savings account that
                doesn&rsquo;t move.
              </p>
            </div>

            <div className="relative overflow-hidden rounded-card border border-brand-border bg-green-card-alt p-8 sm:p-9">
              <span
                className="pointer-events-none absolute -right-12 -top-12 h-[200px] w-[200px] rounded-full bg-brand-blob"
                aria-hidden="true"
              />
              <div className="relative">
                <span className="inline-block rounded-pill bg-brand px-3 py-1.5 font-mono text-[11px] uppercase tracking-eyebrow-tight text-on-brand">
                  The growth seat · RWAX
                </span>
                <h3 className="h-display mb-3 mt-4 text-[24px] sm:text-[26px]">
                  Want the upside? This is the one.
                </h3>
                <p className="text-[15px] leading-[1.62] text-body">
                  RWAX is the small, junior token, and that is exactly why it is explosive. Every
                  dollar of profit above what the safe savers are owed flows to RWAX. It is a{" "}
                  <strong className="font-semibold text-ink">leveraged claim</strong> on the entire
                  protocol&rsquo;s growth, in a token with a fraction of the supply.
                </p>
              </div>
            </div>
          </div>
        </section>

        {/* ---- Bullish block ------------------------------------------- */}
        <section className="relative mb-16 overflow-hidden rounded-hero border border-brand-border bg-ink-card p-8 text-on-dark sm:p-11 lg:mb-[72px]">
          <span
            className="pointer-events-none absolute -right-10 -top-20 h-[340px] w-[340px] rounded-full bg-brand-blob"
            aria-hidden="true"
          />
          <div className="relative">
            <p className="font-mono text-[11px] uppercase tracking-eyebrow-wide text-on-dark-accent">
              Why RWAX traders are bullish
            </p>
            <h2 className="h-display mb-4 mt-3 max-w-[640px] text-[30px] leading-[1.1] sm:text-[38px]">
              A small token sitting on top of a growing pile of assets.
            </h2>
            <p className="mb-9 max-w-[660px] text-[16px] leading-[1.66] text-on-dark-body">
              RWAX exists to absorb the upside. As the protocol grows, with more deposits, more
              yield and stocks rising, the value backing each RWAX rises while the supply barely
              moves. That is the whole bull case: concentrated exposure to everything the protocol
              earns.
            </p>

            <div className="mb-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
              {[
                ["Leverage on growth", "Small supply, big backing. Protocol profit concentrates into few tokens."],
                ["NAV that compounds", "Stock basket plus lending yield push NAV up over time, not just price speculation."],
                ["Real cash rewards", "Stake RWAX and earn USDG from protocol fees. Get paid while you hold."],
                ["Buybacks & premium", "New RWAX only mints above NAV, so issuance is accretive, never dilutive."]
              ].map(([t, b]) => (
                <div key={t} className="border-t-2 border-brand pt-4">
                  <h3 className="h-display mb-1.5 text-[19px]">{t}</h3>
                  <p className="text-[13.5px] leading-[1.55] text-on-dark-muted">{b}</p>
                </div>
              ))}
            </div>

            <p className="mb-[18px] font-mono text-[11px] uppercase tracking-eyebrow-wide text-on-dark-accent">
              How to play it in the protocol
            </p>
            <div className="mb-9 grid gap-4 md:grid-cols-3">
              {[
                ["01 · BUY", "Mint RWAX through the ATM at NAV, or buy it on the RWAX/USDG pool. You now hold the growth tranche."],
                ["02 · STAKE", "Stake into sRWAX to earn a stream of real USDG rewards from protocol fees while you wait for NAV to climb."],
                ["03 · COMPOUND", "As deposits and yield grow, backing per token rises. Claim rewards, restake, and ride the NAV."]
              ].map(([step, body]) => (
                <div key={step} className="rounded-panel border border-white/10 bg-white/[.04] p-[22px]">
                  <p className="mb-2.5 font-mono text-xs text-brand">{step}</p>
                  <p className="text-[14.5px] leading-[1.6] text-on-dark-body2">{body}</p>
                </div>
              ))}
            </div>

            <div className="flex flex-wrap gap-3">
              <Link href="/junior" className="btn-primary">Buy RWAX</Link>
              <Link
                href="/stake"
                className="btn rounded-pill border border-white/20 px-7 py-[15px] text-[15px] text-white hover:bg-white/10"
              >
                Stake for rewards
              </Link>
            </div>

            <p className="mt-7 max-w-[640px] text-[12.5px] leading-[1.5] text-on-dark-muted2">
              RWAX is the junior, higher-risk tranche: it absorbs losses first if the basket falls.
              Higher upside, higher risk, so size accordingly.
            </p>
          </div>
        </section>

        {/* ---- Basket + Secured by ------------------------------------- */}
        <section className="mb-20 grid gap-[18px] lg:grid-cols-2">
          <div className="card p-7 sm:p-[34px]">
            <Eyebrow className="tracking-eyebrow">Equity basket allocation</Eyebrow>
            <p className="mb-6 mt-1 text-[13px] text-hint">
              Held via StockBasketAdapter · priced by Chainlink
              {basket.holdsAssets ? "" : " · showing target weights until the basket is funded"}
            </p>
            <ul className="flex flex-col gap-4">
              {basket.rows.map((r) => {
                const max = Math.max(...basket.rows.map((x) => x.weightBps), 1);
                return (
                  <li key={r.ticker}>
                    <div className="flex items-center gap-3">
                      <StockLogo ticker={r.ticker} size={28} />
                      <div className="min-w-0 flex-1">
                        <div className="flex items-baseline justify-between gap-3">
                          <span className="truncate">
                            <span className="font-mono text-[13px] font-medium">{r.ticker}</span>
                            <span className="ml-2 text-[12.5px] text-hint">{r.name}</span>
                          </span>
                          <span className="shrink-0 font-mono text-[13px] text-body-green">
                            {(r.weightBps / 100).toFixed(0)}%
                          </span>
                        </div>
                        <div className="mt-2 h-[7px] w-full overflow-hidden rounded bg-track">
                          <div
                            className="h-full rounded bg-brand transition-[width] duration-500"
                            style={{ width: `${(r.weightBps / max) * 100}%` }}
                          />
                        </div>
                      </div>
                    </div>
                  </li>
                );
              })}
            </ul>
            {basket.totalUsd18 !== undefined && basket.totalUsd18 > 0n && (
              <p className="mt-6 border-t border-divider pt-4 font-mono text-[12px] text-label">
                Basket value {fmtUsd(basket.totalUsd18, 18, { compact: true })}
              </p>
            )}
          </div>

          <div className="flex flex-col gap-[18px]">
            <div className="card flex-1 p-7 sm:p-[34px]">
              <Eyebrow className="mb-6 tracking-eyebrow">Secured by</Eyebrow>
              <ul className="flex flex-col gap-[18px]">
                <DotItem title="USDG collateral">Paxos-issued, native on Robinhood Chain</DotItem>
                <DotItem title="Chainlink price feeds">
                  USDG/USD 24/7 plus nine equity feeds with a market-hours freeze
                </DotItem>
                <DotItem title="Uniswap V3 TWAP">
                  30-minute mean tick with a spot-deviation guard for RWAX pricing
                </DotItem>
                <DotItem title="Non-upgradeable contracts">
                  No proxies. Immutable safety rails and timelocks.
                </DotItem>
              </ul>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-4 rounded-card bg-ink px-7 py-6 text-white sm:px-[34px]">
              <div>
                <p className="font-display text-[20px]">Full architecture &amp; risk model</p>
                <p className="mt-0.5 text-[13px] text-on-dark-muted">
                  Read the technical whitepaper
                </p>
              </div>
              <Link
                href="/docs"
                className="btn shrink-0 whitespace-nowrap rounded-pill bg-brand px-5 py-3 text-on-brand hover:brightness-[1.06]"
              >
                Docs →
              </Link>
            </div>
          </div>
        </section>
      </div>
    </>
  );
}

/* ---- small pieces --------------------------------------------------- */

function Box({ title, sub, green = false }: { title: string; sub: string; green?: boolean }) {
  return (
    <div
      className={`rounded-panel border p-5 text-center ${
        green ? "border-brand-border bg-green-card" : "border-border bg-surface-sunk"
      }`}
    >
      <p className="font-display text-[24px] sm:text-[26px]">{title}</p>
      <p className={`mt-1 text-[13px] ${green ? "text-body-green" : "text-label"}`}>{sub}</p>
    </div>
  );
}

function Arrow() {
  return (
    <span className="hidden text-center font-mono text-[22px] text-brand lg:block" aria-hidden="true">
      →
    </span>
  );
}

function SplitRow({
  title, sub, pill, green = false
}: { title: string; sub: string; pill: string; green?: boolean }) {
  return (
    <div
      className={`flex items-center justify-between gap-3 rounded-field border px-[18px] py-3.5 ${
        green ? "border-brand-border-strong bg-brand-surface" : "border-border bg-surface-sunk"
      }`}
    >
      <div>
        <p className="text-[14.5px] font-medium">{title}</p>
        <p className="text-[12.5px] text-label">{sub}</p>
      </div>
      <span
        className={`pill shrink-0 ${
          green ? "border-transparent bg-brand text-on-brand" : "border-border-input text-muted-green"
        }`}
      >
        {pill}
      </span>
    </div>
  );
}
