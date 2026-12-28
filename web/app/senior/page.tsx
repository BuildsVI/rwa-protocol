"use client";

import { useProtocol, useSeniorStats, useTokenBalance, USDG_DECIMALS } from "@/lib/protocol";
import { IssuerAbi } from "@/lib/abis";
import { TxForm } from "@/components/TxForm";
import {
  Page, PageHead, Stat, StatRow, DotItem, AddrRow, TwoCol, Eyebrow, PreLaunchNotice
} from "@/components/ui";
import { fmtBps, fmtUsd, fmtDuration, fmtToken } from "@/lib/format";
import { useAccount } from "wagmi";

export default function Senior() {
  const { a } = useProtocol();
  const s = useSeniorStats();
  const { address } = useAccount();
  const usdr = useTokenBalance(a.usdr, 18);
  const susdr = useTokenBalance(a.sUSDR, 18);

  // sUSDR shares out = usdrOut / sharePrice. USDG(6) -> USDR(18) is a 1e12
  // scale-up, minus the mint fee.
  const preview = (amount?: bigint) => {
    if (amount === undefined || s.sharePrice === undefined) return "—";
    const fee = BigInt(s.mintFeeBps ?? 0);
    const net = (amount * (10_000n - fee)) / 10_000n;
    const usdrOut = net * 10n ** 12n;
    const shares = (usdrOut * 10n ** 18n) / s.sharePrice;
    return `≈ ${fmtToken(shares, 18)} sUSDR`;
  };

  return (
    <>
      <PreLaunchNotice />
      <Page>
        <PageHead
          eyebrow="Senior tranche"
          title="USDR / sUSDR"
          lede="Deposit USDG to mint par-stable USDR, then wrap into sUSDR to capture the yield stream. Redeem 1:1 anytime the protocol is healthy; use the cooldown queue when the vault is in strict mode."
        />

        <div className="my-8">
          <StatRow>
            <Stat
              label="Mint fee"
              value={`${s.mintFeeBps ?? "—"} bps`}
              hint="cap 100 bps"
              loading={s.loading}
            />
            <Stat
              label="Redeem fee"
              value={`${s.redeemFeeBps ?? "—"} bps`}
              hint="cap 100 bps"
              loading={s.loading}
            />
            <Stat
              label="Cooldown"
              value={fmtDuration(s.cooldownPeriod)}
              hint="strict mode"
              loading={s.loading}
            />
            <Stat
              label="Yield vesting"
              value={fmtDuration(s.vestingPeriod)}
              hint="JIT-resistant"
              loading={s.loading}
            />
          </StatRow>
        </div>

        <TwoCol>
          <TxForm
            label="USDG amount"
            tokenSymbol="USDG"
            tokenAddress={useProtocol().ext.usdg}
            tokenDecimals={USDG_DECIMALS}
            spender={a.issuer}
            preview={preview}
            action={{
              address: a.issuer,
              abi: IssuerAbi,
              functionName: "depositUSDG",
              // (usdgIn, receiver, minSharesOut). minSharesOut 0 is safe here:
              // the senior mint is at a fixed par rate with no AMM leg, so
              // there is no price to be sandwiched on.
              args: (amt) => [amt, address ?? "0x0", 0n]
            }}
            submitLabel="Deposit & wrap sUSDR"
            secondary={{
              label: "Mint USDR",
              action: {
                address: a.issuer,
                abi: IssuerAbi,
                functionName: "mintUSDR",
                args: (amt) => [amt, address ?? "0x0", 0n]
              }
            }}
          />

          <div className="card flex flex-col p-7 sm:p-8">
            <Eyebrow className="mb-6 tracking-eyebrow-tight">What you get</Eyebrow>
            <ul className="flex flex-col gap-5">
              <DotItem title="Redeemable at par">
                Burn USDR back to USDG 1:1 whenever the protocol is healthy.
              </DotItem>
              <DotItem title="Paid first">
                Senior holders receive protocol yield before the junior tranche.
              </DotItem>
              <DotItem title="JIT-resistant yield">
                Linear vesting means you can&rsquo;t be sandwiched out of rewards.
              </DotItem>
            </ul>

            {address && (
              <div className="mt-6 flex flex-col gap-2 border-t border-divider pt-5">
                <div className="addr-row">
                  <span className="text-label">Your USDR</span>
                  <span className="font-mono text-body-muted">{fmtToken(usdr.value, 18)}</span>
                </div>
                <div className="addr-row">
                  <span className="text-label">Your sUSDR</span>
                  <span className="font-mono text-body-muted">{fmtToken(susdr.value, 18)}</span>
                </div>
              </div>
            )}

            <div className="mt-6 flex flex-col gap-2 border-t border-divider pt-5">
              <AddrRow label="Issuer" address={a.issuer} />
              <AddrRow label="USDR" address={a.usdr} />
              <AddrRow label="sUSDR" address={a.sUSDR} />
            </div>

            <div className="mt-auto flex items-center justify-between gap-3 border-t border-divider pt-5">
              <span className="text-[13px] text-label">Current sUSDR APR</span>
              <span className="font-display text-[26px] text-brand-text sm:text-[28px]">
                {fmtBps(s.targetDividendBps)}
              </span>
            </div>
          </div>
        </TwoCol>
      </Page>
    </>
  );
}
