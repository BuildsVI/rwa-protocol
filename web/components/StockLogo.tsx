/**
 * StockLogo — per-asset marks for the equity basket.
 *
 * Inline SVG, no network requests: the app ships under a strict CSP and every
 * asset has to be self-contained. Each mark is drawn on a tinted rounded tile
 * in the issuer's own brand colour so the basket reads as nine distinct
 * companies at a glance rather than nine identical grey chips.
 *
 * These are simplified, originally-drawn marks — a silhouette apple, a stylised
 * eye, a four-pane grid — not the companies' registered logos. That is
 * deliberate: it keeps the basket legible without reproducing trademarked
 * artwork, and it keeps the whole set visually consistent.
 */

type Props = { ticker: string; size?: number; className?: string };

const TILE: Record<string, { bg: string; fg: string }> = {
  AAPL:  { bg: "#f2f2f4", fg: "#1d1d1f" },
  NVDA:  { bg: "#e8f5e0", fg: "#76b900" },
  MSFT:  { bg: "#eef4fb", fg: "#0067b8" },
  GOOGL: { bg: "#eef3fd", fg: "#4285f4" },
  TSLA:  { bg: "#fdeceb", fg: "#e31937" },
  SPY:   { bg: "#eaf0f8", fg: "#1c4e80" },
  QQQ:   { bg: "#eaf1fa", fg: "#0b6bb5" },
  SLV:   { bg: "#f0f1f3", fg: "#8a8f96" },
  SGOV:  { bg: "#eef4f1", fg: "#2b6b53" }
};
const FALLBACK = { bg: "#f0efe9", fg: "#6b7169" };

function Mark({ ticker, fg }: { ticker: string; fg: string }) {
  switch (ticker) {
    case "AAPL":
      // Apple silhouette: body + bite + leaf.
      return (
        <g fill={fg}>
          <path d="M16.9 12.6c-1 0-2 .5-2.7.5-.7 0-1.6-.5-2.6-.5-2 0-4 1.6-4 4.7 0 1.9.7 3.9 1.6 5.2.8 1.1 1.4 2 2.4 2 .9 0 1.3-.6 2.5-.6s1.5.6 2.5.6c1 0 1.6-1 2.4-2.1.6-.9.9-1.7 1.1-2.2-2.4-1-2.8-4.5-.4-5.8-.8-1.2-2.1-1.8-2.8-1.8z" />
          <path d="M16.6 8c.1 1-.3 1.9-.9 2.6-.6.7-1.5 1.2-2.4 1.1-.1-1 .4-1.9 1-2.6.6-.7 1.6-1.2 2.3-1.1z" />
        </g>
      );
    case "NVDA":
      // Stylised eye.
      return (
        <g fill="none" stroke={fg} strokeWidth="2.1" strokeLinecap="round">
          <path d="M6 16c3-4 6.5-6 10-6s7 2 10 6c-3 4-6.5 6-10 6s-7-2-10-6z" />
          <circle cx="16" cy="16" r="2.6" fill={fg} stroke="none" />
        </g>
      );
    case "MSFT":
      // Four panes.
      return (
        <g fill={fg}>
          <rect x="7" y="7" width="8.4" height="8.4" rx="1" />
          <rect x="16.6" y="7" width="8.4" height="8.4" rx="1" opacity=".78" />
          <rect x="7" y="16.6" width="8.4" height="8.4" rx="1" opacity=".78" />
          <rect x="16.6" y="16.6" width="8.4" height="8.4" rx="1" opacity=".55" />
        </g>
      );
    case "GOOGL":
      // Open ring with a bar — the "G" gesture.
      return (
        <g fill="none" stroke={fg} strokeWidth="2.6" strokeLinecap="round">
          <path d="M22.4 11.2A8 8 0 1 0 24 16h-7.6" />
        </g>
      );
    case "TSLA":
      // T with a yoke.
      return (
        <g fill={fg}>
          <path d="M8.5 9.4c2.2 1.5 4.8 2.3 7.5 2.3s5.3-.8 7.5-2.3l.9 2.1c-1.7 1.1-3.6 1.8-5.6 2.1l-.5 10.1h-4.6l-.5-10.1c-2-.3-3.9-1-5.6-2.1z" />
        </g>
      );
    case "SPY":
      // Rising line over an axis — broad market.
      return (
        <g fill="none" stroke={fg} strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M7 24V8" opacity=".35" />
          <path d="M7 24h18" opacity=".35" />
          <path d="M9 20.5l4.6-4.8 3.4 3 6-7.2" />
          <path d="M23 11.5h-3.4M23 11.5V15" />
        </g>
      );
    case "QQQ":
      // Bar trio, tech index.
      return (
        <g fill={fg}>
          <rect x="7.5" y="17" width="4.6" height="8" rx="1.2" opacity=".55" />
          <rect x="13.7" y="12" width="4.6" height="13" rx="1.2" opacity=".78" />
          <rect x="19.9" y="7.5" width="4.6" height="17.5" rx="1.2" />
        </g>
      );
    case "SLV":
      // Stacked bullion bars.
      return (
        <g fill={fg}>
          <path d="M9.5 13.5h6.4l1.3 3.4H8.2z" opacity=".55" />
          <path d="M16.6 13.5H23l1.3 3.4h-9z" opacity=".75" />
          <path d="M7.6 18.4h8.8l1.4 3.6H6.2z" opacity=".9" />
          <path d="M17.6 18.4h7.2l1.3 3.6h-9.9z" />
        </g>
      );
    case "SGOV":
      // Treasury bill: document with a seal.
      return (
        <g fill="none" stroke={fg} strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <rect x="7.5" y="9" width="17" height="14" rx="2" />
          <path d="M11 14h6M11 18h4" />
          <circle cx="20.5" cy="18" r="2.4" fill={fg} stroke="none" opacity=".85" />
        </g>
      );
    default:
      return (
        <text
          x="16" y="21" textAnchor="middle"
          fontFamily="var(--font-plex-mono), monospace"
          fontSize="11" fontWeight="600" fill={fg}
        >
          {ticker.slice(0, 2)}
        </text>
      );
  }
}

export function StockLogo({ ticker, size = 32, className = "" }: Props) {
  const t = TILE[ticker] ?? FALLBACK;
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 32 32"
      className={`shrink-0 ${className}`}
      role="img"
      aria-label={`${ticker} logo`}
    >
      <rect width="32" height="32" rx="9" fill={t.bg} />
      <Mark ticker={ticker} fg={t.fg} />
    </svg>
  );
}

/** The protocol's own mark: two bars for the two tranches. */
export function ProtocolLogo({ size = 34 }: { size?: number }) {
  return (
    <span
      className="flex shrink-0 flex-col justify-center gap-[3px] rounded-[9px] bg-brand p-2 shadow-mark"
      style={{ width: size, height: size }}
      aria-hidden="true"
    >
      <span className="h-[3.5px] rounded-[2px] bg-white/55" />
      <span className="h-[3.5px] rounded-[2px] bg-white" />
    </span>
  );
}
