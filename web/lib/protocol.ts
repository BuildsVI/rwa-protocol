"use client";

import { useAccount, useChainId, useReadContract, useReadContracts } from "wagmi";
import { getAddresses, getExternal, getChain, isLive, type Address } from "./addresses";
import {
  erc20Abi, RWAXAbi, USDRAbi, sUSDRAbi, TreasuryAbi, NAVOracleAbi, BufferAbi,
  PegControllerAbi, JuniorATMAbi, StockBasketAdapterAbi, RWAXStakingAbi
} from "./abis";

/**
 * Protocol reads.
 *
 * Everything here is batched through multicall3 (deployed on Robinhood Chain at
 * the canonical 0xcA11bde…CA11, verified on-chain), so a screen costs one RPC
 * round trip rather than twenty.
 *
 * Two invariants the UI depends on:
 *   - Reads are DISABLED while `isLive()` is false, i.e. before the protocol has
 *     been deployed to the connected chain. Otherwise every call would hit the
 *     zero address, return "0x", and the UI would confidently render $0.00
 *     everywhere as if the protocol existed and were empty.
 *   - `undefined` means "not loaded", `0n` means "loaded and zero". The
 *     formatters render the first as an em dash and the second as a real zero,
 *     so a stalled RPC never looks like an empty protocol.
 */

const REFETCH = { refetchInterval: 12_000, refetchOnWindowFocus: true } as const;

export function useProtocol() {
  const chainId = useChainId();
  return {
    chainId,
    chain: getChain(chainId),
    a: getAddresses(chainId),
    ext: getExternal(chainId),
    live: isLive(chainId)
  };
}

/** USDG has 6 decimals on Robinhood Chain; RWAX/USDR/sUSDR have 18. */
export const USDG_DECIMALS = 6;
export const WAD_DECIMALS = 18;

// ---------------------------------------------------------------------------
//  Global protocol state — drives the Overview screen and the header.
// ---------------------------------------------------------------------------
export function useProtocolStats() {
  const { a, live, chainId } = useProtocol();

  const { data, isLoading, isError } = useReadContracts({
    query: { enabled: live, ...REFETCH },
    contracts: [
      { address: a.treasury, abi: TreasuryAbi, functionName: "totalCollateralValue", chainId },
      { address: a.treasury, abi: TreasuryAbi, functionName: "juniorNAV", chainId },
      { address: a.treasury, abi: TreasuryAbi, functionName: "redemptionValue", chainId },
      { address: a.usdr, abi: USDRAbi, functionName: "totalSupply", chainId },
      { address: a.rwax, abi: RWAXAbi, functionName: "totalSupply", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "totalAssets", chainId },
      { address: a.buffer, abi: BufferAbi, functionName: "balance", chainId },
      { address: a.buffer, abi: BufferAbi, functionName: "monthsOfCoverX100", chainId },
      { address: a.buffer, abi: BufferAbi, functionName: "targetMonths", chainId },
      { address: a.pegController, abi: PegControllerAbi, functionName: "targetDividendBps", chainId },
      { address: a.pegController, abi: PegControllerAbi, functionName: "dynamicCapBps", chainId },
      { address: a.pegController, abi: PegControllerAbi, functionName: "pokeEnabled", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "rwaxNAV", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "usdgUsd", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "equityMarketOpen", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "stockBasketValueUsd", chainId }
    ]
  });

  const v = <T,>(i: number): T | undefined =>
    data?.[i]?.status === "success" ? (data[i].result as T) : undefined;

  const tcvUsdg = v<bigint>(0);
  const usdrSupply = v<bigint>(3);

  // TCV is USDG-native (6dp); scale to 1e18 USD so it can sit next to the
  // 18-decimal figures without a unit mismatch.
  const tvlUsd18 = tcvUsdg === undefined ? undefined : tcvUsdg * 10n ** 12n;

  return {
    loading: isLoading,
    error: isError,
    live,
    tvlUsd18,
    juniorNavUsdg: v<bigint>(1),
    redemptionValue: v<bigint>(2),
    usdrSupply,
    rwaxSupply: v<bigint>(4),
    susdrAssets: v<bigint>(5),
    bufferBalance: v<bigint>(6),
    bufferMonthsX100: v<bigint>(7),
    bufferTargetMonths: v<number>(8),
    targetDividendBps: v<number>(9),
    dynamicCapBps: v<number>(10),
    pokeEnabled: v<boolean>(11),
    rwaxNav: v<bigint>(12),
    usdgUsd: v<bigint>(13),
    equityMarketOpen: v<boolean>(14),
    basketValueUsd: v<bigint>(15)
  };
}

// ---------------------------------------------------------------------------
//  Senior tranche
// ---------------------------------------------------------------------------
export function useSeniorStats() {
  const { a, live, chainId } = useProtocol();

  const { data, isLoading } = useReadContracts({
    query: { enabled: live, ...REFETCH },
    contracts: [
      { address: a.usdr, abi: USDRAbi, functionName: "mintFeeBps", chainId },
      { address: a.usdr, abi: USDRAbi, functionName: "redeemFeeBps", chainId },
      { address: a.usdr, abi: USDRAbi, functionName: "totalSupply", chainId },
      { address: a.usdr, abi: USDRAbi, functionName: "redemptionValue", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "cooldownPeriod", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "vestingPeriod", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "strictMode", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "totalAssets", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "totalSupply", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "unvested", chainId },
      { address: a.sUSDR, abi: sUSDRAbi, functionName: "vestEnd", chainId },
      { address: a.pegController, abi: PegControllerAbi, functionName: "targetDividendBps", chainId }
    ]
  });

  const v = <T,>(i: number): T | undefined =>
    data?.[i]?.status === "success" ? (data[i].result as T) : undefined;

  const assets = v<bigint>(7);
  const shares = v<bigint>(8);

  // Share price, 1e18. An empty vault is 1:1 by ERC-4626 convention.
  const sharePrice =
    assets === undefined || shares === undefined
      ? undefined
      : shares === 0n
      ? 10n ** 18n
      : (assets * 10n ** 18n) / shares;

  return {
    loading: isLoading,
    mintFeeBps: v<number>(0),
    redeemFeeBps: v<number>(1),
    usdrSupply: v<bigint>(2),
    redemptionValue: v<bigint>(3),
    cooldownPeriod: v<bigint>(4),
    vestingPeriod: v<bigint>(5),
    strictMode: v<boolean>(6),
    vaultAssets: assets,
    vaultShares: shares,
    sharePrice,
    unvested: v<bigint>(9),
    vestEnd: v<bigint>(10),
    targetDividendBps: v<number>(11)
  };
}

// ---------------------------------------------------------------------------
//  Junior tranche
// ---------------------------------------------------------------------------
export function useJuniorStats() {
  const { a, live, chainId } = useProtocol();

  const { data, isLoading } = useReadContracts({
    query: { enabled: live, ...REFETCH },
    contracts: [
      { address: a.juniorATM, abi: JuniorATMAbi, functionName: "premiumThresholdBps", chainId },
      { address: a.juniorATM, abi: JuniorATMAbi, functionName: "subsidyShareBps", chainId },
      { address: a.juniorATM, abi: JuniorATMAbi, functionName: "epochIssueCap", chainId },
      { address: a.juniorATM, abi: JuniorATMAbi, functionName: "epochLength", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "rwaxNAV", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "rwaxPremiumBps", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "equityMarketOpen", chainId },
      { address: a.navOracle, abi: NAVOracleAbi, functionName: "rwaxProvider", chainId },
      { address: a.rwax, abi: RWAXAbi, functionName: "totalSupply", chainId }
    ]
  });

  const v = <T,>(i: number): T | undefined =>
    data?.[i]?.status === "success" ? (data[i].result as T) : undefined;

  const provider = v<Address>(7);
  // Without a TWAP provider the oracle falls back to NAV, so premium is
  // structurally 0 and the ATM can never fire. Surface that as its own state
  // instead of rendering a real-looking "+0.00%".
  const priceOracleWired =
    provider !== undefined &&
    provider.toLowerCase() !== "0x0000000000000000000000000000000000000000";

  return {
    loading: isLoading,
    premiumThresholdBps: v<number>(0),
    subsidyShareBps: v<number>(1),
    epochIssueCap: v<bigint>(2),
    epochLength: v<bigint>(3),
    nav: v<bigint>(4),
    premiumBps: v<bigint>(5),
    equityMarketOpen: v<boolean>(6),
    priceOracleWired,
    rwaxSupply: v<bigint>(8)
  };
}

// ---------------------------------------------------------------------------
//  Staking
// ---------------------------------------------------------------------------
export function useStakingStats() {
  const { a, live, chainId } = useProtocol();
  const { address } = useAccount();

  const { data, isLoading } = useReadContracts({
    query: { enabled: live, ...REFETCH },
    contracts: [
      { address: a.staking, abi: RWAXStakingAbi, functionName: "totalSupply", chainId },
      { address: a.staking, abi: RWAXStakingAbi, functionName: "rewardRate", chainId },
      { address: a.staking, abi: RWAXStakingAbi, functionName: "rewardsDuration", chainId },
      { address: a.staking, abi: RWAXStakingAbi, functionName: "periodFinish", chainId },
      {
        address: a.staking, abi: RWAXStakingAbi, functionName: "earned", chainId,
        args: [address ?? "0x0000000000000000000000000000000000000000"]
      },
      {
        address: a.staking, abi: RWAXStakingAbi, functionName: "balanceOf", chainId,
        args: [address ?? "0x0000000000000000000000000000000000000000"]
      }
    ]
  });

  const v = <T,>(i: number): T | undefined =>
    data?.[i]?.status === "success" ? (data[i].result as T) : undefined;

  const rate = v<bigint>(1);
  const finish = v<bigint>(3);
  const active = finish !== undefined && finish > BigInt(Math.floor(Date.now() / 1000));
  // rewardRate is USDG-per-second at 6dp.
  const perDay = rate === undefined ? undefined : active ? rate * 86_400n : 0n;

  return {
    loading: isLoading,
    totalStaked: v<bigint>(0),
    rewardRate: rate,
    rewardsDuration: v<bigint>(2),
    periodFinish: finish,
    periodActive: active,
    rewardsPerDay: perDay,
    userEarned: address ? v<bigint>(4) : undefined,
    userStaked: address ? v<bigint>(5) : undefined
  };
}

// ---------------------------------------------------------------------------
//  Equity basket — live weights from balances × Chainlink prices.
// ---------------------------------------------------------------------------
export function useBasket() {
  const { a, live, chainId, chain } = useProtocol();
  const entries = chain.basket;
  const adapter = a.stockBasketAdapter;

  const enabled = live && !!adapter;

  const { data: balances } = useReadContracts({
    query: { enabled, ...REFETCH },
    contracts: entries.map((e) => ({
      address: e.token, abi: erc20Abi, functionName: "balanceOf" as const,
      args: [adapter], chainId
    }))
  });

  const { data: prices } = useReadContracts({
    query: { enabled: true, ...REFETCH },
    contracts: entries.map((e) => ({
      address: e.feed,
      abi: [
        {
          name: "latestRoundData", type: "function", stateMutability: "view", inputs: [],
          outputs: [
            { name: "roundId", type: "uint80" }, { name: "answer", type: "int256" },
            { name: "startedAt", type: "uint256" }, { name: "updatedAt", type: "uint256" },
            { name: "answeredInRound", type: "uint80" }
          ]
        }
      ] as const,
      functionName: "latestRoundData" as const,
      chainId
    }))
  });

  const rows = entries.map((e, i) => {
    const bal =
      balances?.[i]?.status === "success" ? (balances[i].result as bigint) : undefined;
    const round =
      prices?.[i]?.status === "success"
        ? (prices[i].result as readonly [bigint, bigint, bigint, bigint, bigint])
        : undefined;

    const priceUsd8 = round ? round[1] : undefined;
    const updatedAt = round ? Number(round[3]) : undefined;
    // Feeds are 8dp, tokens 18dp -> USD value at 1e18.
    const valueUsd18 =
      bal !== undefined && priceUsd8 !== undefined && priceUsd8 > 0n
        ? (bal * priceUsd8) / 10n ** 8n
        : undefined;

    return {
      ...e,
      balance: bal,
      priceUsd8,
      updatedAt,
      valueUsd18,
      /** Feeds publish 24/5; going quiet overnight is the market-hours signal. */
      stale: updatedAt !== undefined && Date.now() / 1000 - updatedAt > 2700
    };
  });

  const totalUsd18 = rows.reduce<bigint | undefined>((acc, r) => {
    if (r.valueUsd18 === undefined) return acc;
    return (acc ?? 0n) + r.valueUsd18;
  }, undefined);

  // Live weights when the basket holds anything; target weights before that,
  // so the allocation chart is meaningful from day one rather than empty.
  const holdsAssets = totalUsd18 !== undefined && totalUsd18 > 0n;
  const withWeights = rows.map((r) => ({
    ...r,
    weightBps: holdsAssets
      ? r.valueUsd18 === undefined
        ? 0
        : Number((r.valueUsd18 * 10_000n) / totalUsd18!)
      : r.targetWeightBps,
    isTarget: !holdsAssets
  }));

  return { rows: withWeights, totalUsd18, holdsAssets };
}

// ---------------------------------------------------------------------------
//  Wallet balances
// ---------------------------------------------------------------------------
export function useTokenBalance(token: Address | undefined, decimals: number) {
  const { address } = useAccount();
  const chainId = useChainId();

  const { data, refetch } = useReadContract({
    address: token,
    abi: erc20Abi,
    functionName: "balanceOf",
    args: address ? [address] : undefined,
    chainId,
    query: { enabled: !!address && !!token && !isZero(token), ...REFETCH }
  });

  return { value: data as bigint | undefined, decimals, refetch };
}

export function useAllowance(
  token: Address | undefined,
  spender: Address | undefined
) {
  const { address } = useAccount();
  const chainId = useChainId();

  const { data, refetch } = useReadContract({
    address: token,
    abi: erc20Abi,
    functionName: "allowance",
    args: address && spender ? [address, spender] : undefined,
    chainId,
    query: {
      enabled: !!address && !!token && !!spender && !isZero(token) && !isZero(spender),
      ...REFETCH
    }
  });

  return { value: data as bigint | undefined, refetch };
}

const isZero = (a?: string) =>
  !a || a.toLowerCase() === "0x0000000000000000000000000000000000000000";
