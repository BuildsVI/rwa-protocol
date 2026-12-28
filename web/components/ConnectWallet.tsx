"use client";

import { useEffect, useRef, useState } from "react";
import { useAccount, useConnect, useDisconnect, useChainId, useSwitchChain } from "wagmi";
import { shortAddr } from "@/lib/format";

/**
 * Wallet connection UI.
 *
 * Built directly on wagmi's EIP-6963-aware `injected` connector rather than on
 * RainbowKit — see lib/wagmi.ts for why. Every installed extension announces
 * itself separately, so the modal lists MetaMask, Rabby, Brave and the rest as
 * distinct entries with their own icons, which is exactly what the design
 * handoff describes.
 *
 * Accessibility, which the design prototype left out entirely: the modal traps
 * focus, closes on Escape, restores focus to the trigger on close, and is
 * labelled as a dialog.
 */

const SUPPORTED = [4663, 46630];

export function ConnectWallet() {
  const { address, isConnected, connector: active } = useAccount();
  const { connectors, connect, isPending, error } = useConnect();
  const { disconnect } = useDisconnect();
  const chainId = useChainId();
  const { switchChain } = useSwitchChain();

  const [modalOpen, setModalOpen] = useState(false);
  const [menuOpen, setMenuOpen] = useState(false);
  const triggerRef = useRef<HTMLButtonElement>(null);

  const wrongNetwork = isConnected && !SUPPORTED.includes(chainId);

  // Dedupe: wagmi surfaces a generic "Injected" entry alongside the EIP-6963
  // announcements, which would show the same wallet twice.
  const wallets = connectors.filter(
    (c, i, all) =>
      c.id !== "injected" || !all.some((o) => o.id !== "injected" && o.name === c.name)
  );

  if (!isConnected) {
    return (
      <>
        <button
          ref={triggerRef}
          onClick={() => setModalOpen(true)}
          className="btn shrink-0 whitespace-nowrap rounded-pill bg-brand px-4 py-2.5 font-mono text-[13px] font-medium text-on-brand hover:brightness-[1.06]"
        >
          Connect
        </button>
        {modalOpen && (
          <Modal onClose={() => { setModalOpen(false); triggerRef.current?.focus(); }}>
            <h2 className="font-display text-[24px]">Connect a wallet</h2>
            <p className="mt-1 text-[13.5px] text-muted">
              Choose a browser wallet to connect to Robinhood Chain.
            </p>

            <div className="mt-5 flex flex-col gap-2.5">
              {wallets.length === 0 && (
                <div className="rounded-field border border-border-head bg-surface px-4 py-5 text-center">
                  <p className="text-[14px] font-medium">No wallet detected</p>
                  <a
                    href="https://ethereum.org/en/wallets/find-wallet/"
                    target="_blank"
                    rel="noreferrer"
                    className="mt-1 inline-block text-[13px] text-brand-text underline underline-offset-4"
                  >
                    Find a wallet →
                  </a>
                </div>
              )}

              {wallets.map((c) => (
                <button
                  key={c.uid}
                  disabled={isPending}
                  onClick={() => {
                    connect(
                      { connector: c },
                      { onSuccess: () => setModalOpen(false) }
                    );
                  }}
                  className="flex items-center gap-3 rounded-field border border-border-head bg-surface px-4 py-3.5 text-left transition hover:border-brand hover:bg-[#f4f9f0] disabled:opacity-50"
                >
                  {c.icon ? (
                    // eslint-disable-next-line @next/next/no-img-element
                    <img src={c.icon} alt="" className="h-[30px] w-[30px] rounded-lg" />
                  ) : (
                    <span className="flex h-[30px] w-[30px] items-center justify-center rounded-lg bg-brand-tint font-mono text-[13px] text-brand-text">
                      {c.name.slice(0, 1)}
                    </span>
                  )}
                  <span className="flex-1 text-[15px] font-semibold">{c.name}</span>
                  <span className="font-mono text-[11px] text-label">Detected</span>
                </button>
              ))}
            </div>

            {error && (
              <p className="mt-4 break-words font-mono text-[11.5px] text-danger-text">
                {error.message.split("\n")[0].slice(0, 160)}
              </p>
            )}

            <p className="mt-5 text-[11.5px] leading-relaxed text-hint">
              By connecting you agree that this software is provided as-is, without
              warranty. RWA Protocol has not been audited by a third party.
            </p>
          </Modal>
        )}
      </>
    );
  }

  if (wrongNetwork) {
    return (
      <button
        onClick={() => switchChain({ chainId: 4663 })}
        className="btn shrink-0 whitespace-nowrap rounded-pill border border-danger/40 bg-danger-tint px-4 py-2.5 font-mono text-[13px] text-danger-text hover:brightness-95"
      >
        <span className="dot h-1.5 w-1.5 bg-danger" />
        Wrong network
      </button>
    );
  }

  return (
    <div className="relative shrink-0">
      <button
        ref={triggerRef}
        onClick={() => setMenuOpen((v) => !v)}
        aria-expanded={menuOpen}
        className="btn whitespace-nowrap rounded-pill border border-brand-border-strong bg-brand-surface px-4 py-2.5 font-mono text-[13px] text-on-brand hover:brightness-[.98]"
      >
        {shortAddr(address)}
      </button>

      {menuOpen && (
        <>
          <div
            className="fixed inset-0 z-40"
            onClick={() => setMenuOpen(false)}
            aria-hidden="true"
          />
          <div className="absolute right-0 top-[calc(100%+8px)] z-50 w-[280px] rounded-[18px] border border-border-head bg-surface p-5 shadow-dropdown">
            <p className="font-mono text-[11px] uppercase tracking-eyebrow-tight text-label">
              Connected
            </p>
            <p className="mt-1.5 font-mono text-[14px]">{shortAddr(address, 10, 8)}</p>
            {active?.name && (
              <p className="mt-0.5 text-[13px] text-muted">{active.name}</p>
            )}

            <div className="mt-4 flex items-center justify-between border-t border-divider pt-4 text-[13px]">
              <span className="text-label">Network</span>
              <span className="font-mono text-body-muted">
                {chainId === 4663 ? "Robinhood Chain" : "RH Testnet"}
              </span>
            </div>

            <button
              onClick={() => { disconnect(); setMenuOpen(false); }}
              className="mt-4 w-full rounded-field border border-transparent bg-danger-tint px-4 py-2.5 text-[13.5px] font-medium text-danger-text transition hover:brightness-95"
            >
              Disconnect
            </button>
          </div>
        </>
      )}
    </div>
  );
}

/* ------------------------------------------------------------------ */

function Modal({ children, onClose }: { children: React.ReactNode; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") { onClose(); return; }
      if (e.key !== "Tab" || !ref.current) return;

      // Focus trap.
      const focusable = ref.current.querySelectorAll<HTMLElement>(
        'button, a[href], input, [tabindex]:not([tabindex="-1"])'
      );
      if (focusable.length === 0) return;
      const first = focusable[0];
      const last = focusable[focusable.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault(); last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault(); first.focus();
      }
    };

    document.addEventListener("keydown", onKey);
    const prevOverflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    ref.current?.querySelector<HTMLElement>("button")?.focus();

    return () => {
      document.removeEventListener("keydown", onKey);
      document.body.style.overflow = prevOverflow;
    };
  }, [onClose]);

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center bg-[rgba(20,32,26,.5)] p-4 backdrop-blur-[4px]"
      onClick={onClose}
    >
      <div
        ref={ref}
        role="dialog"
        aria-modal="true"
        aria-label="Connect a wallet"
        onClick={(e) => e.stopPropagation()}
        className="w-full max-w-[420px] rounded-card border border-border-head bg-[#f7f5ee] p-7 shadow-modal"
      >
        {children}
      </div>
    </div>
  );
}
