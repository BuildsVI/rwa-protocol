"use client";

import { WagmiProvider } from "wagmi";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useState } from "react";
import { config } from "@/lib/wagmi";

/**
 * The QueryClient is created inside the component rather than at module scope:
 * at module scope it would be shared across requests during SSR, leaking one
 * user's cached reads into another's first paint.
 */
export function Providers({ children }: { children: React.ReactNode }) {
  const [queryClient] = useState(
    () =>
      new QueryClient({
        defaultOptions: {
          queries: {
            // On-chain state moves at block time; refetching faster just burns
            // RPC quota.
            staleTime: 10_000,
            retry: 2,
            refetchOnWindowFocus: true
          }
        }
      })
  );

  return (
    <WagmiProvider config={config}>
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    </WagmiProvider>
  );
}
