"use client";

import Link from "next/link";
import { useEffect, useState, type ReactNode } from "react";
import { useChainId } from "wagmi";
import { explorerAddress, isLive } from "@/lib/addresses";
import { shortAddr, isZeroAddr } from "@/lib/format";

/* ------------------------------------------------------------------ */
/*  Text bits                                                          */
/* ------------------------------------------------------------------ */

export function Eyebrow({ children, className = "" }: { children: ReactNode; className?: string }) {
  return <p className={`eyebrow ${className}`}>{children}</p>;
}

export function SectionHead({
  eyebrow, title, lede, className = ""
}: { eyebrow?: string; title: ReactNode; lede?: ReactNode; className?: string }) {
  return (
    <div className={className}>
      {eyebrow && <Eyebrow className="mb-3">{eyebrow}</Eyebrow>}
      <h2 className="h-display max-w-[640px] text-[32px] leading-[1.08] sm:text-[40px] lg:text-[44px]">
        {title}
      </h2>
      {lede && (
        <p className="mt-3 max-w-[660px] text-[16px] leading-[1.62] text-body-muted sm:text-[17px]">
          {lede}
        </p>
      )}
    </div>
  );
}

export function PageHead({
  eyebrow, title, lede
}: { eyebrow: string; title: string; lede: string }) {
  return (
    <div className="max-w-[760px]">
      <Eyebrow className="mb-3">{eyebrow}</Eyebrow>
      <h1 className="h-display text-[36px] leading-[1.05] sm:text-[46px]">{title}</h1>
      <p className="mt-4 text-[16px] leading-[1.62] text-body-muted sm:text-[17px]">{lede}</p>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/*  Values                                                             */
/* ------------------------------------------------------------------ */

/**
 * A single figure. `value` of `undefined` renders a skeleton rather than a
 * zero, so a slow RPC never reads as "the protocol is empty".
 */
export function Stat({
  label, value, hint, accent = false, loading = false
}: {
  label: string; value: ReactNode; hint?: ReactNode; accent?: boolean; loading?: boolean;
}) {
  return (
    <div className="stat-card">
      <p className="stat-label">{label}</p>
      {loading ? (
        <div className="skeleton mt-3 h-8 w-24" />
      ) : (
        <p className={`stat-value ${accent ? "text-brand-text" : ""}`}>{value}</p>
      )}
      {hint && <p className="stat-hint">{hint}</p>}
    </div>
  );
}

export function StatRow({ children }: { children: ReactNode }) {
  return (
    <div className="grid grid-cols-2 gap-3.5 lg:grid-cols-4">{children}</div>
  );
}

/** Big paired figure used inside the hero and tranche cards. */
export function BigStat({
  value, suffix, label, accent = false, loading = false
}: {
  value: ReactNode; suffix?: string; label: string; accent?: boolean; loading?: boolean;
}) {
  return (
    <div>
      {loading ? (
        <div className="skeleton h-10 w-28" />
      ) : (
        <p className={`font-display text-[34px] font-medium leading-none sm:text-[40px] ${accent ? "text-brand-text" : ""}`}>
          {value}
          {suffix && <span className="text-[20px] text-label"> {suffix}</span>}
        </p>
      )}
      <p className="mt-2 font-mono text-[11px] uppercase tracking-eyebrow text-muted-green">{label}</p>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/*  Lists                                                              */
/* ------------------------------------------------------------------ */

export function DotItem({ title, children }: { title: string; children: ReactNode }) {
  return (
    <li className="flex gap-[13px]">
      <span className="dot mt-[6px] bg-brand" />
      <div>
        <p className="text-[14.5px] font-semibold">{title}</p>
        <p className="mt-0.5 text-[13px] leading-[1.55] text-label">{children}</p>
      </div>
    </li>
  );
}

/** Address row with an explorer link, or a clear "not deployed" state. */
export function AddrRow({ label, address }: { label: string; address?: string }) {
  const chainId = useChainId();
  if (isZeroAddr(address)) {
    return (
      <div className="addr-row">
        <span className="text-label">{label}</span>
        <span className="font-mono text-hint">not deployed</span>
      </div>
    );
  }
  return (
    <div className="addr-row">
      <span className="text-label">{label}</span>
      <Link
        href={explorerAddress(chainId, address!)}
        target="_blank"
        rel="noreferrer"
        className="font-mono text-body-muted underline-offset-4 hover:text-brand-text hover:underline"
      >
        {shortAddr(address)}
      </Link>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/*  Market status                                                      */
/* ------------------------------------------------------------------ */

/**
 * NYSE regular-trading-hours check in America/New_York.
 *
 * This is a client-side approximation: it does not know about market holidays
 * or half-days. Wherever the on-chain answer is available
 * (`NAVOracle.equityMarketOpen()`, which reads real feed staleness) that is
 * used instead and this only fills in before the read resolves.
 */
export function useMarketHours() {
  const [open, setOpen] = useState<boolean | undefined>(undefined);

  useEffect(() => {
    const check = () => {
      const parts = new Intl.DateTimeFormat("en-US", {
        timeZone: "America/New_York",
        weekday: "short", hour: "2-digit", minute: "2-digit", hour12: false
      }).formatToParts(new Date());
      const get = (t: string) => parts.find((p) => p.type === t)?.value ?? "";
      const day = get("weekday");
      const minutes = Number(get("hour")) * 60 + Number(get("minute"));
      const weekday = !["Sat", "Sun"].includes(day);
      setOpen(weekday && minutes >= 570 && minutes < 960);
    };
    check();
    const id = setInterval(check, 30_000);
    return () => clearInterval(id);
  }, []);

  return open;
}

export function MarketDot({ open, label }: { open?: boolean; label?: string }) {
  const isOpen = open === true;
  return (
    <span className="inline-flex items-center gap-2 font-mono text-xs text-body-muted">
      <span
        className={`dot h-1.5 w-1.5 animate-pulse2 ${isOpen ? "bg-brand" : "bg-danger"}`}
        aria-hidden="true"
      />
      {label ?? (open === undefined ? "Checking markets" : isOpen ? "Markets open" : "Markets closed")}
    </span>
  );
}

/* ------------------------------------------------------------------ */
/*  Pre-launch banner                                                  */
/* ------------------------------------------------------------------ */

/**
 * Shown until the protocol has actually been deployed to the connected chain.
 * Without it the whole app would render zeros and look like a live protocol
 * with no users, which is worse than saying plainly that it is not live yet.
 */
export function PreLaunchNotice() {
  const chainId = useChainId();
  if (isLive(chainId)) return null;
  return (
    <div className="container-page pt-5">
      <div className="flex flex-wrap items-center gap-x-3 gap-y-1 rounded-panel border border-border-strong bg-surface-sunk px-5 py-4">
        <span className="pill border-border-strong bg-surface text-body-muted">
          <span className="dot h-1.5 w-1.5 bg-hint" />
          Not deployed
        </span>
        <p className="text-[13.5px] text-body-muted">
          Contracts are not live on this network yet, so every figure below reads as
          unavailable rather than zero. Addresses populate automatically after the launch.
        </p>
      </div>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/*  Layout                                                             */
/* ------------------------------------------------------------------ */

export function Page({ children }: { children: ReactNode }) {
  return (
    <div className="container-page animate-fade pb-20 pt-10 sm:pb-24 sm:pt-14">{children}</div>
  );
}

export function TwoCol({ children }: { children: ReactNode }) {
  return <div className="grid items-stretch gap-[18px] lg:grid-cols-2">{children}</div>;
}
