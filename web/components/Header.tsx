"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { ConnectWallet } from "./ConnectWallet";
import { useAccount, useChainId, useSwitchChain } from "wagmi";
import { ProtocolLogo } from "./StockLogo";
import { getChain } from "@/lib/addresses";

const TABS = [
  { href: "/", label: "Overview" },
  { href: "/senior", label: "Senior" },
  { href: "/junior", label: "Junior" },
  { href: "/stake", label: "Stake" },
  { href: "/vault", label: "Vault" },
  { href: "/docs", label: "Docs" }
];

const SUPPORTED = [4663, 46630];

export function Header() {
  const pathname = usePathname();
  const chainId = useChainId();
  const { isConnected } = useAccount();
  const { switchChain } = useSwitchChain();

  const wrongNetwork = isConnected && !SUPPORTED.includes(chainId);
  const chainName = getChain(chainId).name;

  const isActive = (href: string) =>
    href === "/" ? pathname === "/" : pathname.startsWith(href);

  return (
    <header className="sticky top-0 z-40 border-b border-border-head bg-canvas/[.82] backdrop-blur-[14px]">
      <div className="container-page flex items-center gap-4 py-3.5 lg:gap-[22px]">
        <Link href="/" className="flex shrink-0 items-center gap-[11px]" aria-label="RWA Protocol home">
          <ProtocolLogo />
          <span className="hidden font-display text-[22px] font-medium tracking-[-.01em] sm:block">
            RWA Protocol
          </span>
        </Link>

        <div className="flex-1" />

        <nav
          className="flex items-center gap-0.5 overflow-x-auto rounded-pill border border-border-head bg-surface p-[5px]"
          aria-label="Primary"
        >
          {TABS.map((t) => {
            const active = isActive(t.href);
            return (
              <Link
                key={t.href}
                href={t.href}
                aria-current={active ? "page" : undefined}
                className={`whitespace-nowrap rounded-pill px-3 py-2 text-[13px] font-medium transition lg:px-4 lg:py-[9px] lg:text-sm ${
                  active ? "bg-brand text-on-brand" : "text-muted hover:text-ink"
                }`}
              >
                {t.label}
              </Link>
            );
          })}
        </nav>

        <div className="flex-1" />

        {wrongNetwork ? (
          <button
            onClick={() => switchChain({ chainId: 4663 })}
            className="hidden items-center gap-[7px] whitespace-nowrap rounded-pill border border-danger/40 bg-danger-tint px-3 py-2 font-mono text-[12.5px] text-danger-text transition hover:brightness-95 md:inline-flex"
          >
            <span className="dot h-1.5 w-1.5 bg-danger" />
            Wrong network
          </button>
        ) : (
          <span className="hidden items-center gap-[7px] whitespace-nowrap rounded-pill border border-border-head bg-surface px-3 py-2 font-mono text-[12.5px] text-body-muted md:inline-flex">
            <span className="dot h-1.5 w-1.5 bg-brand shadow-dot" />
            {chainName}
          </span>
        )}

        <ConnectWallet />
      </div>
    </header>
  );
}
