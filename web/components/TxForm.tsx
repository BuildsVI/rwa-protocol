"use client";

import { useEffect, useMemo, useState, type ReactNode } from "react";
import Link from "next/link";
import {
  useAccount, useChainId, useSwitchChain,
  useWaitForTransactionReceipt, useWriteContract
} from "wagmi";
import type { Abi, Address } from "viem";
import { erc20Abi } from "@/lib/abis";
import { explorerTx, isLive } from "@/lib/addresses";
import { fmtToken, parseAmount, toInputString, isZeroAddr } from "@/lib/format";
import { useAllowance, useTokenBalance } from "@/lib/protocol";

/**
 * Amount field + approve/submit flow.
 *
 * Handles the states the design prototype left open: not connected, wrong
 * network, protocol not deployed, zero or unparseable amount, insufficient
 * balance, approval needed, pending, confirming, reverted, and success — each
 * as a distinct, non-clickable-if-invalid button state rather than a button
 * that always looks ready and fails on click.
 *
 * Amounts stay bigint end to end. The MAX button copies the exact balance
 * string rather than a rounded float, so "max" really does mean the whole
 * balance and the transaction does not revert for one wei.
 */

export type TxAction = {
  address: Address;
  abi: Abi | readonly unknown[];
  functionName: string;
  /** Built from the parsed amount at submit time. */
  args: (amount: bigint) => readonly unknown[];
  value?: (amount: bigint) => bigint;
};

type Props = {
  label: string;
  tokenSymbol: string;
  tokenAddress?: Address;
  tokenDecimals: number;
  /** Contract that needs the ERC-20 allowance. Omit for native-ETH flows. */
  spender?: Address;
  action: TxAction;
  submitLabel: string;
  /** Optional second action rendered beside the primary one. */
  secondary?: { label: string; action: TxAction };
  /** Live preview of what the user receives. */
  preview?: (amount: bigint | undefined) => ReactNode;
  previewLabel?: string;
  variant?: "green" | "neutral";
  disabledReason?: string;
  onSuccess?: () => void;
};

export function TxForm({
  label, tokenSymbol, tokenAddress, tokenDecimals, spender, action, submitLabel,
  secondary, preview, previewLabel = "You receive", variant = "green",
  disabledReason, onSuccess
}: Props) {
  const [input, setInput] = useState("");
  const [stage, setStage] = useState<"idle" | "approve" | "submit">("idle");

  const { isConnected } = useAccount();
  const chainId = useChainId();
  const { switchChain } = useSwitchChain();
  const live = isLive(chainId);
  const supported = chainId === 4663 || chainId === 46630;

  const balance = useTokenBalance(tokenAddress, tokenDecimals);
  const allowance = useAllowance(tokenAddress, spender);

  const amount = useMemo(() => parseAmount(input, tokenDecimals), [input, tokenDecimals]);

  const { writeContract, data: hash, isPending, error, reset } = useWriteContract();
  const { isLoading: confirming, isSuccess } = useWaitForTransactionReceipt({ hash });

  useEffect(() => {
    if (!isSuccess) return;
    if (stage === "approve") {
      allowance.refetch();
      setStage("idle");
      reset();
    } else {
      setInput("");
      setStage("idle");
      balance.refetch();
      allowance.refetch();
      onSuccess?.();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isSuccess]);

  const needsApproval =
    !!spender &&
    !!tokenAddress &&
    !isZeroAddr(tokenAddress) &&
    amount !== undefined &&
    allowance.value !== undefined &&
    allowance.value < amount;

  const insufficient =
    amount !== undefined && balance.value !== undefined && amount > balance.value;

  const busy = isPending || confirming;

  // One ordered list of reasons; the first match wins, so the button always
  // explains the actual blocker instead of a generic "disabled".
  const blocked =
    disabledReason ? disabledReason
    : !isConnected ? "Connect a wallet"
    : !supported ? "Switch to Robinhood Chain"
    : !live ? "Not deployed yet"
    : amount === undefined ? "Enter an amount"
    : insufficient ? `Insufficient ${tokenSymbol}`
    : null;

  const green = variant === "green";

  function run(a: TxAction, which: "approve" | "submit") {
    if (amount === undefined) return;
    setStage(which);
    writeContract({
      address: a.address,
      abi: a.abi as Abi,
      functionName: a.functionName,
      args: a.args(amount),
      ...(a.value ? { value: a.value(amount) } : {})
    });
  }

  function approve() {
    if (!tokenAddress || !spender || amount === undefined) return;
    setStage("approve");
    writeContract({
      address: tokenAddress,
      abi: erc20Abi,
      functionName: "approve",
      args: [spender, amount]
    });
  }

  return (
    <div className={green ? "card-green p-6 sm:p-8" : "card p-6 sm:p-8"}>
      <div className="flex items-baseline justify-between gap-3">
        <label
          htmlFor={`amt-${label}`}
          className={green ? "eyebrow-green" : "eyebrow-tight"}
        >
          {label}
        </label>
        {isConnected && balance.value !== undefined && (
          <button
            type="button"
            onClick={() => setInput(toInputString(balance.value, tokenDecimals))}
            className="font-mono text-[11px] text-label transition hover:text-brand-text"
          >
            {fmtToken(balance.value, tokenDecimals)} {tokenSymbol} · MAX
          </button>
        )}
      </div>

      <div
        className={`field mt-3 ${
          green ? "border-brand-border-strong" : "border-border-input bg-surface-sunk"
        }`}
      >
        <input
          id={`amt-${label}`}
          className="field-input"
          inputMode="decimal"
          autoComplete="off"
          placeholder="0.00"
          value={input}
          onChange={(e) => setInput(e.target.value)}
        />
        <span className="field-suffix">{tokenSymbol}</span>
      </div>

      {preview && (
        <div className="mt-3.5 flex items-center justify-between font-mono text-[13px] text-body-green">
          <span>{previewLabel}</span>
          <span>{preview(amount)}</span>
        </div>
      )}

      <div className="mt-5 flex flex-wrap gap-2.5">
        {blocked ? (
          <button
            type="button"
            className="btn-block"
            disabled={isConnected && supported}
            onClick={() => {
              if (!supported && isConnected) switchChain({ chainId: 4663 });
            }}
          >
            {blocked}
          </button>
        ) : needsApproval ? (
          <button type="button" className="btn-block" disabled={busy} onClick={approve}>
            {busy ? txLabel(isPending, confirming) : `Approve ${tokenSymbol}`}
          </button>
        ) : (
          <>
            <button
              type="button"
              className={green ? "btn-block flex-1" : "btn-ink w-full flex-1"}
              disabled={busy}
              onClick={() => run(action, "submit")}
            >
              {busy ? txLabel(isPending, confirming) : submitLabel}
            </button>
            {secondary && (
              <button
                type="button"
                className={green ? "btn-outline" : "btn-outline-neutral"}
                disabled={busy}
                onClick={() => run(secondary.action, "submit")}
              >
                {secondary.label}
              </button>
            )}
          </>
        )}
      </div>

      <TxStatus hash={hash} chainId={chainId} error={error} success={isSuccess && stage === "idle"} />
    </div>
  );
}

function txLabel(pending: boolean, confirming: boolean) {
  if (pending) return "Confirm in wallet…";
  if (confirming) return "Confirming…";
  return "Working…";
}

export function TxStatus({
  hash, chainId, error, success
}: { hash?: `0x${string}`; chainId: number; error?: Error | null; success?: boolean }) {
  if (error) {
    return (
      <p className="mt-3.5 break-words font-mono text-[11.5px] leading-relaxed text-danger-text">
        {cleanError(error)}
      </p>
    );
  }
  if (hash) {
    return (
      <p className="mt-3.5 font-mono text-[11.5px] text-label">
        {success ? "Confirmed · " : "Submitted · "}
        <Link
          href={explorerTx(chainId, hash)}
          target="_blank"
          rel="noreferrer"
          className="underline underline-offset-4 hover:text-brand-text"
        >
          view transaction
        </Link>
      </p>
    );
  }
  return null;
}

/**
 * Wallet errors arrive as multi-paragraph dumps with the whole request body.
 * Surface the one line a user can act on.
 */
function cleanError(e: Error): string {
  const m = e.message ?? String(e);
  if (/user rejected|denied transaction/i.test(m)) return "Transaction rejected in wallet.";
  const revert = m.match(/reverted with (?:the following reason|custom error)?:?\s*\n?(.+)/i);
  if (revert) return revert[1].split("\n")[0].trim();
  const short = m.match(/^(.*?)(?:\n|$)/);
  return (short ? short[1] : m).slice(0, 180);
}
