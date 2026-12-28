"use client";

import { useState, type ReactNode } from "react";
import { StockLogo } from "@/components/StockLogo";
import { Page } from "@/components/ui";
import { useProtocol } from "@/lib/protocol";

const SECTIONS = [
  { id: "abstract",     n: "01", label: "Abstract",       title: "A par-stable, two-tranche protocol" },
  { id: "architecture", n: "02", label: "Architecture",   title: "System architecture" },
  { id: "senior",       n: "03", label: "Senior tranche", title: "USDR / sUSDR mechanics" },
  { id: "junior",       n: "04", label: "Junior tranche", title: "RWAX & the equity basket" },
  { id: "yield",        n: "05", label: "Yield & peg",    title: "Yield path & peg defense" },
  { id: "oracle",       n: "06", label: "Oracle & risk",  title: "Oracle & circuit breaker" },
  { id: "tokenomics",   n: "07", label: "Tokenomics",     title: "Tokens & fee flow" },
  { id: "security",     n: "08", label: "Security",       title: "Security & governance" }
] as const;

type Id = (typeof SECTIONS)[number]["id"];

export default function Docs() {
  const [active, setActive] = useState<Id>("abstract");
  const sec = SECTIONS.find((s) => s.id === active)!;

  return (
    <Page>
      <div className="grid gap-10 lg:grid-cols-[230px_1fr] lg:gap-14">
        <nav className="lg:sticky lg:top-24 lg:self-start" aria-label="Whitepaper sections">
          <p className="mb-4 px-3.5 font-mono text-[11px] uppercase tracking-eyebrow text-label">
            Whitepaper
          </p>
          <div className="flex gap-1 overflow-x-auto pb-2 lg:flex-col lg:gap-0.5 lg:overflow-visible lg:pb-0">
            {SECTIONS.map((s) => (
              <button
                key={s.id}
                onClick={() => setActive(s.id)}
                aria-current={active === s.id ? "true" : undefined}
                className={`whitespace-nowrap rounded-[10px] px-3.5 py-2.5 text-left text-[13.5px] font-medium transition ${
                  active === s.id
                    ? "border border-border bg-surface text-ink"
                    : "border border-transparent text-muted hover:text-ink"
                }`}
              >
                {s.label}
              </button>
            ))}
          </div>
        </nav>

        <article key={active} className="min-w-0 max-w-article animate-fade">
          <p className="mb-3 font-mono text-xs uppercase tracking-eyebrow-tight text-brand-text">
            {sec.n} · {sec.label}
          </p>
          <h1 className="h-display mb-6 text-[32px] leading-[1.08] sm:text-[40px]">{sec.title}</h1>
          <Body id={active} />
        </article>
      </div>
    </Page>
  );
}

/* ------------------------------------------------------------------ */

function P({ children }: { children: ReactNode }) {
  return <p className="mb-[18px] text-[16px] leading-[1.72] text-body sm:text-[16.5px]">{children}</p>;
}
function S({ children }: { children: ReactNode }) {
  return <strong className="font-semibold text-ink">{children}</strong>;
}
function Code({ children }: { children: ReactNode }) {
  return <code className="font-mono text-[13.5px] text-body-muted">{children}</code>;
}
function H2({ children }: { children: ReactNode }) {
  return <h2 className="h-display mb-4 mt-9 text-[24px]">{children}</h2>;
}
function Ascii({ children }: { children: string }) {
  return (
    <div className="scroll-x mb-6 rounded-panel border border-border bg-surface-subtle p-6">
      <pre className="whitespace-pre font-mono text-[12px] leading-[1.7] text-body-green">
        {children}
      </pre>
    </div>
  );
}
function Callout({ title, children, accent = true }: { title: string; children: ReactNode; accent?: boolean }) {
  return (
    <div className={`mb-6 border-l-[3px] py-0.5 pl-5 ${accent ? "border-brand" : "border-border-strong"}`}>
      <p className="mb-1 text-[15.5px] font-semibold">{title}</p>
      <p className="text-[15px] leading-[1.68] text-body-muted">{children}</p>
    </div>
  );
}
function MiniCard({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="rounded-[14px] border border-border bg-surface p-5">
      <p className="mb-1.5 font-mono text-[14px] font-medium">{title}</p>
      <p className="text-[14px] leading-relaxed text-body-green">{children}</p>
    </div>
  );
}

function Body({ id }: { id: Id }) {
  const { chain } = useProtocol();

  switch (id) {
    case "abstract":
      return (
        <>
          <P>
            RWA Protocol splits a single pool of collateral into two claims with different risk.
            The <S>senior</S> claim, USDR, targets one dollar and is paid first. The{" "}
            <S>junior</S> claim, RWAX, takes what is left over — all of the upside, and the losses
            first if the collateral falls.
          </P>
          <P>
            Collateral is <S>USDG</S>, the Paxos-issued dollar native to Robinhood Chain. It is put
            to work in two places: lending markets, and a curated basket of tokenized equities held
            by the <Code>StockBasketAdapter</Code> and priced by Chainlink. Both throw off return;
            the waterfall decides who gets it.
          </P>
          <P>
            Nothing here is upgradeable. There are no proxies, no admin key that can rewrite logic,
            and the module registry is frozen at deploy time by <Code>RWAX.finalize()</Code>. What
            governance can change is bounded by hard-coded ceilings in the contracts themselves.
          </P>

          <div className="scroll-x mt-8 overflow-hidden rounded-panel border border-border bg-surface">
            <table className="w-full border-collapse text-left">
              <thead>
                <tr className="border-b border-border bg-table-head">
                  {["Field", "Mainnet", "Testnet"].map((h) => (
                    <th key={h} className="px-4 py-3 font-mono text-[11px] uppercase tracking-eyebrow-tight text-label">
                      {h}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="text-[13.5px]">
                {[
                  ["Chain ID", "4663", "46630"],
                  ["Collateral", "USDG (6 dp)", "Mock USDG"],
                  ["Equity feeds", "9 Chainlink, 24/5", "Mock aggregators"],
                  ["AMM", "Uniswap V3 (SwapRouter02)", "Uniswap V3"]
                ].map((row) => (
                  <tr key={row[0]} className="border-b border-divider last:border-0">
                    {row.map((c, i) => (
                      <td key={i} className={`px-4 py-3 ${i === 0 ? "text-ink" : "font-mono text-body-muted"}`}>
                        {c}
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      );

    case "architecture":
      return (
        <>
          <P>
            The whole protocol is deployed in one transaction by <Code>ProtocolFactory</Code>.
            Robinhood Chain lifts the contract size limit to 96 KB, four times Ethereum&rsquo;s, so
            there is no need to split the deployer across several contracts.
          </P>
          <P>
            The factory holds governor rights only for the duration of that transaction: it uses
            them to register the eight modules and pre-whitelist the yield distributor, then calls{" "}
            <Code>finalize()</Code> and hands governance over. Afterwards it has no privileges at
            all — the registry can never gain a new module.
          </P>

          <Ascii>{`  Depositor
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
                          │ NAVOracle  │◄── Chainlink + Uniswap TWAP
                          └─────┬──────┘
                                │ assertHealthy()
                                ▼
                          ┌────────────┐
                          │ JuniorATM  │──► FeeSplitter ──► Staking / Ops / Reserve
                          └────────────┘`}</Ascii>

          <H2>Core modules</H2>
          <div className="grid gap-3 sm:grid-cols-2">
            <MiniCard title="Treasury">
              Holds USDG, routes it to adapters, and owns all NAV and redemption-value accounting.
              Everything is denominated in USDG-native units.
            </MiniCard>
            <MiniCard title="YieldDistributor">
              Turns harvested USDG into par USDR and vests it into sUSDR. Spills to the Buffer when
              a breaker is tripped or the dividend cap is hit, and draws back out when needed.
            </MiniCard>
            <MiniCard title="PegController">
              Adjusts the senior dividend rate, at-par windows and redemption premium once per
              epoch. Rate-limited and permissionless to call.
            </MiniCard>
            <MiniCard title="JuniorATM">
              Mints RWAX only when it trades above NAV, sells it, and splits proceeds between the
              Treasury and the senior subsidy.
            </MiniCard>
          </div>
        </>
      );

    case "senior":
      return (
        <>
          <P>
            USDR mints 1:1 against USDG at par, less a mint fee that stays in the Treasury and
            therefore accrues to the junior tranche. Redemption pays out at{" "}
            <Code>Treasury.redemptionValue()</Code>, which is par whenever total collateral covers
            the senior supply and pro-rata when it does not. USDR is a par <em>target</em>, not a
            par guarantee — the junior tranche absorbs losses first, and only when it is fully
            wiped out does senior take any.
          </P>
          <P>
            The primary mint path is whitelist-gated at the token level. Only the{" "}
            <Code>Issuer</Code>, the <Code>USDRZapper</Code> and the <Code>YieldDistributor</Code>{" "}
            can call it, so the supply can never be inflated by an arbitrary caller.
          </P>

          <Callout title="JIT protection">
            Yield does not land in the vault as a lump. <Code>dropYield()</Code> vests it linearly
            over 14 days, so depositing immediately before a distribution captures almost none of
            it. A sandwich has to hold the position for the whole vesting window to be worth
            anything, at which point it is not a sandwich but a deposit.
          </Callout>

          <Callout title="Cooldown mode" accent={false}>
            In strict mode, exits go through a queue: <Code>cooldown()</Code> burns your shares and
            reserves the underlying USDR at today&rsquo;s price, and <Code>claim()</Code> pays it
            out after the cooldown. Reserved assets are excluded from{" "}
            <Code>totalAssets()</Code>, so queuing does not inflate the share price for everyone
            else and a later redeemer cannot drain the USDR backing an open ticket.
          </Callout>
        </>
      );

    case "junior":
      return (
        <>
          <P>
            RWAX is the residual claim. Its NAV is total collateral minus senior liabilities,
            divided by supply — so every dollar the protocol earns above what USDR is owed lands on
            a fixed, small token supply. That concentration is the entire thesis, and equally the
            entire risk: the basket falling hits RWAX before it touches USDR.
          </P>
          <P>
            New supply comes only from the ATM, and only when RWAX trades at a premium to NAV above
            the threshold. Minting into a premium and selling raises NAV per token for existing
            holders, which makes issuance accretive by construction rather than by policy.
          </P>
          <P>
            The basket routes through Uniswap V3 pools that already exist on Robinhood Chain, so
            the protocol never had to bootstrap equity liquidity. Depth varies a great deal by
            name — the largest books are several hundred thousand USDG, the smallest a few tens of
            thousands — and rebalances are sized against the live book rather than the target
            weight.
          </P>

          <div className="mt-8 rounded-panel border border-border bg-surface p-6">
            <p className="mb-5 font-mono text-[11px] uppercase tracking-eyebrow text-label">
              Target basket weights
            </p>
            <ul className="flex flex-col gap-3.5">
              {chain.basket.map((b) => {
                const max = Math.max(...chain.basket.map((x) => x.targetWeightBps));
                return (
                  <li key={b.ticker} className="flex items-center gap-3">
                    <StockLogo ticker={b.ticker} size={24} />
                    <span className="w-[52px] shrink-0 font-mono text-[13px]">{b.ticker}</span>
                    <span className="h-[6px] flex-1 overflow-hidden rounded bg-track">
                      <span
                        className="block h-full rounded bg-brand"
                        style={{ width: `${(b.targetWeightBps / max) * 100}%` }}
                      />
                    </span>
                    <span className="w-10 shrink-0 text-right font-mono text-[13px] text-body-muted">
                      {b.targetWeightBps / 100}%
                    </span>
                  </li>
                );
              })}
            </ul>
          </div>
        </>
      );

    case "yield":
      return (
        <>
          <P>
            Yield reaches senior holders along one path, and every step of it is permissioned or
            capped:
          </P>
          <Ascii>{`  adapters
     │  Treasury.harvest()      ← high-water mark, perf fee skimmed
     ▼
  YieldDistributor.push()
     │
     ├─ breaker tripped? ──────► Buffer          (deferred, not lost)
     ├─ above dividend cap? ───► Buffer          (excess parked)
     │
     ▼  within cap
  USDR minted at par ─────────► sUSDR.dropYield()
                                  └─ vests linearly over 14d`}</Ascii>
          <P>
            <Code>harvest()</Code> only recognises gains above a high-water mark, so a loss followed
            by a recovery does not pay a performance fee twice on the same dollar. The distributor
            then enforces a rolling annual cap: senior can never be paid more than{" "}
            <Code>dynamicCapBps</Code> of USDR supply in a year, no matter how well the basket does.
            Everything above the cap goes to the Buffer.
          </P>
          <P>
            The Buffer is a two-way reserve. Yield spills in when the protocol over-earns or a
            breaker fires, and <Code>drawFromBuffer()</Code> pulls it back out to hold the senior
            rate steady when base yield falls short. The draw is governor-gated and still passes
            through the breaker and the dividend cap, so it cannot be used to pay a dividend the
            protocol has not earned.
          </P>
          <P>
            <Code>PegController.poke()</Code> runs at most once per epoch and is permissionless.
            It nudges the dividend rate up when USDR trades below par and down when it trades
            above, arms at-par mint and redeem windows on deep deviations, and is hard-capped at
            20% APR regardless of what the arithmetic asks for.
          </P>
        </>
      );

    case "oracle":
      return (
        <>
          <P>
            <Code>NAVOracle.assertHealthy()</Code> is the single gate. The ATM and the peg
            controller both call it before doing anything, so if it reverts the protocol freezes
            rather than acting on prices it does not trust.
          </P>
          <div className="my-7 flex flex-col gap-3">
            {[
              ["1", "USDG depeg", "USDG/USD outside a 100 bps band, or the feed gone stale past its heartbeat. Ceiling of 500 bps; governance cannot widen it further."],
              ["2", "Junior underwater", "Redemption value below 500 bps under par, meaning the junior tranche is exhausted and senior is starting to take losses. Ceiling 2000 bps."],
              ["3", "Equity feeds stale", "Any basket feed past its heartbeat. Equity feeds publish 24/5, so this fires every night and every weekend — by design."]
            ].map(([n, t, b]) => (
              <div key={n} className="flex gap-4 rounded-panel border border-border bg-surface p-5">
                <span className="font-display text-[24px] text-brand-text">{n}</span>
                <div>
                  <p className="mb-1 font-medium">{t}</p>
                  <p className="text-[14px] leading-relaxed text-body-muted">{b}</p>
                </div>
              </div>
            ))}
          </div>
          <P>
            The third breaker is the one that surprises people. Tokenized equities trade around the
            clock, but their Chainlink feeds follow the underlying market. Rather than pretend a
            Saturday price is real, the protocol treats feed silence as the market-hours signal and
            stops minting junior supply until Monday.
          </P>
          <P>
            RWAX itself is priced by a <S>30-minute arithmetic-mean-tick TWAP</S> over the
            RWAX/USDG pool, not by spot. A single-block push does not move it; moving it requires
            holding an off-market price for the full window against arbitrage. The provider also
            refuses to answer when spot has diverged from the mean by more than 10%, which catches
            a manipulation in progress instead of pricing off a half-poisoned average. The USDG/USD
            feed is applied on top, so a USDG depeg propagates into the RWAX price rather than
            being assumed away.
          </P>
        </>
      );

    case "tokenomics":
      return (
        <>
          <div className="grid gap-3 sm:grid-cols-2">
            <MiniCard title="USDR">
              Senior par-stable. ERC-20 with permit. Whitelist-gated primary mint, denylist for
              compliance, hard 1% ceilings on both fees.
            </MiniCard>
            <MiniCard title="sUSDR">
              ERC-4626 over USDR. Yield arrives as share-price growth through linear vesting.
              Optional cooldown-only exit.
            </MiniCard>
            <MiniCard title="RWAX">
              Junior NAV token and the protocol&rsquo;s module registry. 1,000,000,000 fixed at
              genesis; the only later mint path is the ATM, above NAV.
            </MiniCard>
            <MiniCard title="sRWAX">
              Non-transferable staking receipt, 1:1 with staked RWAX. Earns USDG, never rebases,
              so NAV accounting stays exact.
            </MiniCard>
          </div>

          <H2>Fee flow</H2>
          <P>
            Pool fees accrue to the <Code>LiquidityManager</Code> and are collected to the{" "}
            <Code>FeeSplitter</Code>, whose destinations and split are immutable at construction.
            Anyone can trigger a distribution; the caller has no influence on where it goes.
          </P>
          <div className="flex flex-col gap-2.5">
            {[
              ["Staking rewards → sRWAX", "50%", true],
              ["Operations", "20%", false],
              ["Strategic reserve", "30%", false]
            ].map(([label, pct, accent]) => (
              <div
                key={label as string}
                className="flex items-center justify-between rounded-chip border border-border bg-surface px-5 py-4"
              >
                <span className="text-[14.5px]">{label}</span>
                <span className={`font-mono text-[14px] ${accent ? "text-brand-text" : "text-body-muted"}`}>
                  {pct} USDG
                </span>
              </div>
            ))}
          </div>
          <P>
            <span className="mt-5 block" />
            Any RWAX that reaches the splitter is forwarded raw to the reserve and never sold — the
            protocol holds its own equity rather than dumping it into its own book.
          </P>
        </>
      );

    case "security":
      return (
        <>
          <ul className="mb-8 flex flex-col gap-5">
            {[
              ["Multisig governor", "Day-one governance is a single dedicated key, rotated to a Safe once the protocol is proven. StrategicReserve and FeeSplitter fix their governor and destinations at construction, so rotating those requires a redeploy — a deliberate trade of flexibility for predictability."],
              ["Guardian pause", "A separate guardian key can denylist addresses and disable a basket asset without being able to move funds or change economics."],
              ["No proxy, no upgrade", "Every contract is deployed final. There is no implementation slot to hijack and no timelock to race, because there is nothing to upgrade."],
              ["Immutable safety rails", "Fee ceilings, the 20% dividend cap, the reserve's per-action limit and its execution delay are all constants in bytecode. A fully compromised governor still cannot exceed them."]
            ].map(([t, b]) => (
              <li key={t} className="flex gap-[13px]">
                <span className="dot mt-[7px] bg-brand" />
                <div>
                  <p className="text-[15px] font-semibold">{t}</p>
                  <p className="mt-1 text-[14.5px] leading-relaxed text-body-muted">{b}</p>
                </div>
              </li>
            ))}
          </ul>

          <div className="rounded-panel border border-border bg-surface-subtle p-6 text-[13.5px] leading-relaxed text-label">
            Licensed BUSL-1.1. This page is a summary written for readers, not a specification —
            where it disagrees with the contracts, the contracts are authoritative. The protocol
            has not been through a third-party audit; the junior tranche in particular is a
            high-risk instrument that absorbs losses first. Size accordingly.
          </div>
        </>
      );
  }
}
