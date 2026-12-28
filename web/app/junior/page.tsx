"use client";

import Link from "next/link";
import { useAccount } from "wagmi";
import { useProtocol, useJuniorStats, useTokenBalance, USDG_DECIMALS } from "@/lib/protocol";
import { RWAXZapperAbi } from "@/lib/abis";
import { TxForm } from "@/components/TxForm";
import {
  Page, PageHead, Stat, StatRow, DotItem, AddrRow, TwoCol, PreLaunchNotice, useMarketHours
} from "@/components/ui";
import { fmtBps, fmtBpsSigned, fmtUsd, fmtCompact, fmtToken } from "@/lib/format";

export default function Junior() {
  const { a, ext } = useProtocol();
  const j = useJuniorStats();
  const { address } = useAccount();
  const rwax = useTokenBalance(a.rwax, 18);
  const clientOpen = useMarketHours();

  const marketOpen = j.equityMarketOpen ?? clientOpen;

  // RWAX out ≈ usdgIn / NAV, ignoring pool slippage. The zapper enforces the
  // real minimum on-chain; this is an indication, not a quote.
  const preview = (amount?: bigint) => {
    if (amount === undefined || j.nav === undefined || j.nav === 0n) return "—";
    const usdgUsd18 = amount * 10n ** 12n;
    const out = (usdgUsd18 * 10n ** 18n) / j.nav;
    return `≈ ${fmtToken(out, 18)} RWAX`;
  };

  const frozen = marketOpen === false;

  return (
    <>
      <PreLaunchNotice />
      <Page>
        <PageHead
          eyebrow="Junior tranche"
          title="RWAX"
          lede="Buy RWAX against the protocol's USDG pool and stake it in one transaction. New supply only ever mints through the ATM above NAV, so issuance is accretive. Issuance freezes outside NYSE hours, when equity feeds go stale and the circuit breaker fires."
        />

        <div className="my-6">
          <span
            className={`pill ${
              frozen ? "border-danger/30 bg-danger-tint text-danger-text" : "border-border-strong bg-surface text-body-muted"
            }`}
          >
            <span
              className={`dot h-[7px] w-[7px] animate-pulse2 ${frozen ? "bg-danger" : "bg-brand"}`}
            />
            ATM window: {marketOpen === undefined ? "checking" : frozen ? "Frozen" : "Open"}
          </span>
        </div>

        <div className="mb-8">
          <StatRow>
            <Stat
              label="Premium"
              value={
                j.priceOracleWired
                  ? fmtBpsSigned(j.premiumBps)
                  : "—"
              }
              hint={j.priceOracleWired ? "vs NAV" : "TWAP oracle not wired"}
              accent={j.priceOracleWired && (j.premiumBps ?? 0n) > 0n}
              loading={j.loading}
            />
            <Stat
              label="Threshold"
              value={fmtBps(j.premiumThresholdBps)}
              hint="min to fire"
              loading={j.loading}
            />
            <Stat
              label="Epoch cap"
              value={fmtCompact(j.epochIssueCap, 18)}
              hint={`RWAX / ${j.epochLength ? Number(j.epochLength) / 3600 : 4}h`}
              loading={j.loading}
            />
            <Stat
              label="Subsidy"
              value={fmtBps(j.subsidyShareBps)}
              hint="to sUSDR"
              loading={j.loading}
            />
          </StatRow>
        </div>

        <TwoCol>
          <TxForm
            variant="neutral"
            label="USDG in"
            tokenSymbol="USDG"
            tokenAddress={ext.usdg}
            tokenDecimals={USDG_DECIMALS}
            spender={a.zapper}
            preview={preview}
            previewLabel="Estimated RWAX out"
            action={{
              address: a.zapper,
              abi: RWAXZapperAbi,
              functionName: "buyAndStake",
              // (usdgIn, minRwaxOut, receiver). This one DOES route through an
              // AMM, so a zero minimum would be sandwichable — 2% tolerance
              // against the NAV-implied amount.
              args: (amt) => {
                const nav = j.nav ?? 0n;
                const min =
                  nav === 0n ? 0n : ((amt * 10n ** 12n * 10n ** 18n) / nav) * 98n / 100n;
                return [amt, min, address ?? "0x0"];
              }
            }}
            submitLabel="Buy RWAX & stake"
            disabledReason={frozen ? "Frozen — equity market closed" : undefined}
          />

          <div className="relative flex flex-col overflow-hidden rounded-card border border-brand-border bg-green-card p-7 sm:p-8">
            <span
              className="pointer-events-none absolute -right-10 -top-10 h-[170px] w-[170px] rounded-full bg-brand-blob"
              aria-hidden="true"
            />
            <div className="relative flex h-full flex-col">
              <span className="mb-6 inline-block self-start rounded-pill bg-brand px-3 py-1.5 font-mono text-[11px] uppercase tracking-eyebrow-tight text-on-brand">
                The growth tranche
              </span>
              <ul className="flex flex-col gap-5">
                <DotItem title="Leveraged on protocol growth">
                  Small supply captures all the upside above what USDR is owed.
                </DotItem>
                <DotItem title="Accretive issuance">
                  New RWAX only mints above NAV, so buyers add value and never dilute you.
                </DotItem>
                <DotItem title="Stake for real rewards">
                  Stake into sRWAX to earn a USDG stream from protocol fees.
                </DotItem>
              </ul>

              {address && (
                <div className="rule-green mt-6 flex flex-col gap-2 pt-5">
                  <div className="addr-row">
                    <span className="text-muted-green">Your RWAX</span>
                    <span className="font-mono text-body-green">{fmtToken(rwax.value, 18)}</span>
                  </div>
                </div>
              )}

              <div className="rule-green mt-6 flex flex-col gap-2 pt-5">
                <AddrRow label="RWAX" address={a.rwax} />
                <AddrRow label="JuniorATM" address={a.juniorATM} />
                <AddrRow label="RWAX/USDG pool" address={useProtocol().chain.pool.rwaxUsdg} />
              </div>

              <div className="rule-green mt-6 flex items-center justify-between gap-3 pt-5">
                <span className="text-[13px] text-muted-green">NAV per RWAX</span>
                <span className="font-display text-[26px] sm:text-[28px]">
                  {fmtUsd(j.nav, 18)}
                </span>
              </div>

              <Link href="/stake" className="btn-outline mt-6 w-full">
                Stake RWAX for rewards →
              </Link>
            </div>
          </div>
        </TwoCol>

        {!j.priceOracleWired && j.loading === false && (
          <p className="mt-6 rounded-panel border border-border-strong bg-surface-sunk px-5 py-4 text-[13.5px] text-body-muted">
            The RWAX TWAP oracle is not wired yet, so the ATM premium reads as unavailable rather
            than 0%. Until it is, <code className="font-mono">JuniorATM.execute()</code> cannot
            fire and RWAX trades on the pool alone. Buying and staking through the zapper works
            normally.
          </p>
        )}
      </Page>
    </>
  );
}
