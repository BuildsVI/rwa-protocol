"use client";

import { useAccount, useChainId, useWaitForTransactionReceipt, useWriteContract } from "wagmi";
import { useProtocol, useStakingStats, useTokenBalance, USDG_DECIMALS } from "@/lib/protocol";
import { RWAXStakingAbi } from "@/lib/abis";
import { TxForm, TxStatus } from "@/components/TxForm";
import {
  Page, PageHead, Stat, StatRow, DotItem, AddrRow, TwoCol, Eyebrow, PreLaunchNotice
} from "@/components/ui";
import { fmtToken, fmtDuration, fmtCompact } from "@/lib/format";

export default function Stake() {
  const { a, ext } = useProtocol();
  const st = useStakingStats();
  const { address } = useAccount();
  const chainId = useChainId();
  const rwax = useTokenBalance(a.rwax, 18);

  const { writeContract, data: hash, error, isPending } = useWriteContract();
  const { isLoading: confirming, isSuccess } = useWaitForTransactionReceipt({ hash });
  const busy = isPending || confirming;

  const call = (fn: "claim" | "exit") =>
    writeContract({ address: a.staking, abi: RWAXStakingAbi, functionName: fn, args: [] });

  return (
    <>
      <PreLaunchNotice />
      <Page>
        <PageHead
          eyebrow="Staking"
          title="Stake RWAX"
          lede="Stake RWAX to receive non-transferable sRWAX and earn a stream of USDG rewards funded by protocol fees and ATM premium. Synthetix-style rewardPerToken accounting, so your share accrues every block."
        />

        <div className="my-8">
          <StatRow>
            <Stat
              label="TVL staked"
              value={fmtCompact(st.totalStaked, 18)}
              hint="RWAX"
              loading={st.loading}
            />
            <Stat
              label="Rewards rate"
              value={st.rewardsPerDay === undefined ? "—" : fmtToken(st.rewardsPerDay, USDG_DECIMALS)}
              hint={st.periodActive ? "USDG / day" : "no active period"}
              accent={st.periodActive}
              loading={st.loading}
            />
            <Stat
              label="Your stake"
              value={address ? fmtToken(st.userStaked, 18) : "—"}
              hint={address ? "sRWAX" : "connect a wallet"}
              loading={st.loading}
            />
            <Stat
              label="Reward window"
              value={fmtDuration(st.rewardsDuration)}
              hint="duration"
              loading={st.loading}
            />
          </StatRow>
        </div>

        <TwoCol>
          <TxForm
            variant="neutral"
            label="RWAX to stake"
            tokenSymbol="RWAX"
            tokenAddress={a.rwax}
            tokenDecimals={18}
            spender={a.staking}
            action={{
              address: a.staking,
              abi: RWAXStakingAbi,
              functionName: "stake",
              args: (amt) => [amt]
            }}
            submitLabel="Stake"
            secondary={{
              label: "Unstake",
              action: {
                address: a.staking,
                abi: RWAXStakingAbi,
                functionName: "unstake",
                args: (amt) => [amt]
              }
            }}
          />

          <div className="card flex flex-col p-7 sm:p-8">
            <Eyebrow className="mb-6 tracking-eyebrow-tight">How staking pays</Eyebrow>
            <ul className="flex flex-col gap-5">
              <DotItem title="Real USDG, not emissions">
                Rewards come from protocol fees and ATM premium: actual cash flow.
              </DotItem>
              <DotItem title="Keep your RWAX exposure">
                You still hold the upside on NAV while you earn the reward stream.
              </DotItem>
              <DotItem title="Claim or exit anytime">
                Synthetix-style accounting; your share accrues every block.
              </DotItem>
            </ul>

            <div className="mt-6 flex flex-col gap-2 border-t border-divider pt-5">
              <div className="addr-row">
                <span className="text-label">Claimable</span>
                <span className="font-mono text-brand-text">
                  {address ? `${fmtToken(st.userEarned, USDG_DECIMALS)} USDG` : "—"}
                </span>
              </div>
              <div className="addr-row">
                <span className="text-label">Your RWAX balance</span>
                <span className="font-mono text-body-muted">{fmtToken(rwax.value, 18)}</span>
              </div>
            </div>

            <div className="mt-5 flex gap-2.5">
              <button
                className="btn-outline-neutral flex-1"
                disabled={!address || busy || !st.userEarned || st.userEarned === 0n}
                onClick={() => call("claim")}
              >
                {busy ? "Working…" : "Claim rewards"}
              </button>
              <button
                className="btn-outline-neutral flex-1"
                disabled={!address || busy || !st.userStaked || st.userStaked === 0n}
                onClick={() => call("exit")}
              >
                Exit all
              </button>
            </div>
            <TxStatus hash={hash} chainId={chainId} error={error} success={isSuccess} />

            <div className="mt-6 flex flex-col gap-2 border-t border-divider pt-5">
              <AddrRow label="RWAXStaking" address={a.staking} />
              <AddrRow label="Reward token (USDG)" address={ext.usdg} />
            </div>
          </div>
        </TwoCol>
      </Page>
    </>
  );
}
