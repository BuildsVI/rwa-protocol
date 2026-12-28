import { formatUnits, parseUnits } from "viem";

/**
 * Formatting helpers.
 *
 * Rule enforced throughout the app: on-chain amounts stay bigint until the
 * moment they are rendered. `parseFloat` on a token amount silently loses
 * precision above 2^53 and rounds the last few wei off every input, so the
 * only float conversion happens here, at the display boundary.
 */

const DASH = "—";

/** True when a read has not resolved yet (as opposed to resolving to zero). */
export const isPending = (v: unknown): v is undefined => v === undefined || v === null;

export function fmtUsd(
  v: bigint | undefined,
  decimals = 6,
  opts: { digits?: number; compact?: boolean } = {}
): string {
  if (isPending(v)) return DASH;
  const n = Number(formatUnits(v, decimals));
  const { digits, compact } = opts;

  if (compact && Math.abs(n) >= 1000) {
    return `$${abbreviate(n)}`;
  }
  // Sub-cent values need more places or they all render as "$0.00".
  const d = digits ?? (n !== 0 && Math.abs(n) < 0.01 ? 6 : 2);
  return n.toLocaleString(undefined, {
    style: "currency",
    currency: "USD",
    minimumFractionDigits: d,
    maximumFractionDigits: d
  });
}

export function fmtNumber(v: bigint | undefined, decimals = 18, digits = 4): string {
  if (isPending(v)) return DASH;
  const n = Number(formatUnits(v, decimals));
  return n.toLocaleString(undefined, {
    minimumFractionDigits: digits,
    maximumFractionDigits: digits
  });
}

/** Token amount with sensible precision for its magnitude. */
export function fmtToken(v: bigint | undefined, decimals = 18): string {
  if (isPending(v)) return DASH;
  const n = Number(formatUnits(v, decimals));
  if (n === 0) return "0";
  if (Math.abs(n) >= 1_000_000) return abbreviate(n);
  if (Math.abs(n) >= 1) return n.toLocaleString(undefined, { maximumFractionDigits: 4 });
  return n.toLocaleString(undefined, { maximumFractionDigits: 8 });
}

export function fmtCompact(v: bigint | undefined, decimals = 18): string {
  if (isPending(v)) return DASH;
  return abbreviate(Number(formatUnits(v, decimals)));
}

function abbreviate(n: number): string {
  const abs = Math.abs(n);
  const sign = n < 0 ? "-" : "";
  if (abs >= 1e12) return `${sign}${(abs / 1e12).toFixed(2)}T`;
  if (abs >= 1e9) return `${sign}${(abs / 1e9).toFixed(2)}B`;
  if (abs >= 1e6) return `${sign}${(abs / 1e6).toFixed(2)}M`;
  if (abs >= 1e3) return `${sign}${(abs / 1e3).toFixed(1)}k`;
  return `${sign}${abs.toLocaleString(undefined, { maximumFractionDigits: 2 })}`;
}

/** bps -> "7.00%". Accepts number or bigint, signed or not. */
export function fmtBps(bps: number | bigint | undefined, digits = 2): string {
  if (isPending(bps)) return DASH;
  const n = Number(bps);
  return `${(n / 100).toFixed(digits)}%`;
}

/** Signed bps with an explicit sign, for premium/deviation readouts. */
export function fmtBpsSigned(bps: number | bigint | undefined, digits = 2): string {
  if (isPending(bps)) return DASH;
  const n = Number(bps);
  const s = (n / 100).toFixed(digits);
  return n > 0 ? `+${s}%` : `${s}%`;
}

/** 1e18 ratio -> percentage string. */
export function fmtWadPct(v: bigint | undefined, digits = 2): string {
  if (isPending(v)) return DASH;
  return `${(Number(formatUnits(v, 18)) * 100).toFixed(digits)}%`;
}

export function shortAddr(a?: string, lead = 6, tail = 4): string {
  if (!a || a.length < lead + tail + 2) return a ?? DASH;
  return `${a.slice(0, lead)}…${a.slice(-tail)}`;
}

export const isZeroAddr = (a?: string) =>
  !a || a.toLowerCase() === "0x0000000000000000000000000000000000000000";

/** monthsOfCoverX100 -> "14.2 mo", with the uint256 max sentinel handled. */
export function fmtMonths(x100: bigint | undefined): string {
  if (isPending(x100)) return DASH;
  // Buffer returns type(uint256).max to mean "infinite cover" (dividend is 0).
  if (x100 > 10n ** 12n) return "∞";
  return `${(Number(x100) / 100).toFixed(1)} mo`;
}

export function fmtDuration(seconds: number | bigint | undefined): string {
  if (isPending(seconds)) return DASH;
  const s = Number(seconds);
  if (s % 86400 === 0) return `${s / 86400} d`;
  if (s % 3600 === 0) return `${s / 3600} h`;
  if (s % 60 === 0) return `${s / 60} min`;
  return `${s} s`;
}

/**
 * Parse user input to bigint. Returns undefined for anything that is not a
 * usable positive amount, so callers can disable the submit button rather
 * than sending a zero-value transaction.
 */
export function parseAmount(input: string, decimals: number): bigint | undefined {
  const t = input.trim();
  if (!t) return undefined;
  if (!/^\d*\.?\d*$/.test(t)) return undefined;
  try {
    const v = parseUnits(t as `${number}`, decimals);
    return v > 0n ? v : undefined;
  } catch {
    return undefined;
  }
}

/** Full-precision value for a MAX button — never round-trips through a float. */
export function toInputString(v: bigint | undefined, decimals: number): string {
  if (isPending(v)) return "";
  return formatUnits(v, decimals);
}

/** Apply a slippage tolerance in bps to a quoted amount. */
export function applySlippage(amount: bigint, bps: number): bigint {
  return (amount * BigInt(10_000 - bps)) / 10_000n;
}
