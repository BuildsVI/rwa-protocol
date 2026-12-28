"use client";

import { useState } from "react";
import { useAccount, useChainId, useWaitForTransactionReceipt, useWriteContract } from "wagmi";
import { useProtocol, useSeniorStats, useTokenBalance } from "@/lib/protocol";
import { sUSDRAbi } from "@/lib/abis";
import { TxForm, TxStatus } from "@/components/TxForm";
import {
  Page, PageHead, Stat, StatRow, AddrRow, Eyebrow, PreLaunchNotice
} from "@/components/ui";
import { fmtToken, fmtNumber, fmtDuration, parseAmount, toInputString } from "@/lib/format";

export default function Vault() {
  const { a } = useProtocol();
  const s = useSeniorStats();
  const { address } = useAccount();
  const chainId = useChainId();
  const shares = useTokenBalance(a.sUSDR, 18);

  const [ticketId, setTicketId] = useState("");
  const [cooldownAmt, setCooldownAmt] = useState("");

  const { writeContract, data: hash, error, isPending } = useWriteContract();
  const { isLoading: confirming, isSuccess } = useWaitForTransactionReceipt({ hash });
  const busy = isPending || confirming;

  const cdShares = parseAmount(cooldownAmt, 18);

  // Vesting drip: unvested USDR released per day over the remaining window.
  const now = BigInt(Math.floor(Date.now() / 1000));
  const remaining =
    s.vestEnd !== undefined && s.vestEnd > now ? s.vestEnd - now : 0n;
  const dripPerDay =
    s.unvested !== undefined && remaining > 0n
      ? (s.unvested * 86_400n) / remaining
      : 0n;

  return (
    <>
      <PreLaunchNotice />
      <Page>
        <PageHead
          eyebrow="Vault"
          title="sUSDR"
          lede="Deposit USDR to mint sUSDR. Yield accrues as share-price growth via linear vesting, so it cannot be captured just-in-time. When the vault is in strict mode, redemptions go through the cooldown queue."
        />

        <div className="my-8">
          <StatRow>
            <Stat
              label="Share price"
              value={fmtNumber(s.sharePrice, 18, 4)}
              hint="USDR per sUSDR"
              loading={s.loading}
            />
            <Stat
              label="Vesting drip"
              value={dripPerDay > 0n ? fmtToken(dripPerDay, 18) : "—"}
              hint={`linear · ${fmtDuration(s.vestingPeriod)}`}
              accent={dripPerDay > 0n}
              loading={s.loading}
            />
            <Stat
              label="Cooldown"
              value={fmtDuration(s.cooldownPeriod)}
              hint="strict mode"
              loading={s.loading}
            />
            <Stat
              label="Strict mode"
              value={s.strictMode === undefined ? "—" : s.strictMode ? "On" : "Off"}
              hint={s.strictMode ? "cooldown required" : "instant withdraw"}
              loading={s.loading}
            />
          </StatRow>
        </div>

        <div className="grid gap-[18px] lg:grid-cols-2">
          <TxForm
            label="Deposit"
            tokenSymbol="USDR"
            tokenAddress={a.usdr}
            tokenDecimals={18}
            spender={a.sUSDR}
            previewLabel="You receive"
            preview={(amt) => {
              if (amt === undefined || s.sharePrice === undefined || s.sharePrice === 0n) return "—";
              return `≈ ${fmtToken((amt * 10n ** 18n) / s.sharePrice, 18)} sUSDR`;
            }}
            action={{
              address: a.sUSDR,
              abi: sUSDRAbi,
              functionName: "deposit",
              args: (amt) => [amt, address ?? "0x0"]
            }}
            submitLabel="Deposit → mint sUSDR"
          />

          <div className="card flex flex-col p-7 sm:p-8">
            <Eyebrow className="mb-2 tracking-eyebrow-tight">Redeem</Eyebrow>
            <p className="mb-5 text-[13px] leading-relaxed text-label">
              {s.strictMode
                ? "Strict mode is on: queue a cooldown ticket, then claim it after the cooldown period. Your assets are reserved the moment you queue, so the share price for everyone else is unaffected."
                : "Strict mode is off, so instant redemption is available. The cooldown queue still works if you prefer to lock in a share price now."}
            </p>

            {address && (
              <div className="mb-5 flex items-center justify-between gap-3 rounded-field border border-border-input bg-surface-sunk px-4 py-3">
                <span className="text-[13px] text-label">Your sUSDR</span>
                <button
                  type="button"
                  className="font-mono text-[13px] text-body-muted transition hover:text-brand-text"
                  onClick={() => setCooldownAmt(toInputString(shares.value, 18))}
                >
                  {fmtToken(shares.value, 18)} · MAX
                </button>
              </div>
            )}

            <label htmlFor="cd" className="eyebrow-tight">
              Shares to queue
            </label>
            <div className="field mt-2.5 border-border-input bg-surface-sunk">
              <input
                id="cd"
                className="field-input !text-[22px]"
                inputMode="decimal"
                placeholder="0.00"
                value={cooldownAmt}
                onChange={(e) => setCooldownAmt(e.target.value)}
              />
              <span className="field-suffix">sUSDR</span>
            </div>

            <div className="mt-4 flex flex-col gap-2.5">
              <button
                className="btn-outline-neutral"
                disabled={!address || busy || cdShares === undefined}
                onClick={() =>
                  writeContract({
                    address: a.sUSDR,
                    abi: sUSDRAbi,
                    functionName: "cooldown",
                    args: [cdShares!]
                  })
                }
              >
                {busy ? "Working…" : "Queue cooldown"}
              </button>

              {!s.strictMode && (
                <button
                  className="btn-outline-neutral"
                  disabled={!address || busy || cdShares === undefined}
                  onClick={() =>
                    writeContract({
                      address: a.sUSDR,
                      abi: sUSDRAbi,
                      functionName: "redeem",
                      args: [cdShares!, address ?? "0x0", address ?? "0x0"]
                    })
                  }
                >
                  Redeem instantly
                </button>
              )}

              <div className="mt-2 flex gap-2.5">
                <input
                  className="w-full min-w-0 rounded-field border border-border-input bg-surface-sunk px-4 py-3 font-mono text-[13px] outline-none"
                  inputMode="numeric"
                  placeholder="Ticket ID"
                  value={ticketId}
                  onChange={(e) => setTicketId(e.target.value)}
                  aria-label="Cooldown ticket ID"
                />
                <button
                  className="btn-outline-neutral shrink-0"
                  disabled={!address || busy || !/^\d+$/.test(ticketId)}
                  onClick={() =>
                    writeContract({
                      address: a.sUSDR,
                      abi: sUSDRAbi,
                      functionName: "claim",
                      args: [BigInt(ticketId), address ?? "0x0"]
                    })
                  }
                >
                  Claim ticket
                </button>
              </div>
            </div>

            <TxStatus hash={hash} chainId={chainId} error={error} success={isSuccess} />

            <p className="mt-4 text-[12px] leading-relaxed text-hint">
              Your ticket ID is emitted in the <code className="font-mono">CooldownStarted</code>{" "}
              event of the queue transaction — open it on the explorer to read it.
            </p>

            <div className="mt-auto flex flex-col gap-2 border-t border-divider pt-5">
              <AddrRow label="sUSDR" address={a.sUSDR} />
              <AddrRow label="USDR" address={a.usdr} />
            </div>
          </div>
        </div>
      </Page>
    </>
  );
}
