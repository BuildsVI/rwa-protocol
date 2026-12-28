import { http, createConfig, createStorage, cookieStorage } from "wagmi";
import { injected } from "wagmi/connectors";
import { robinhood, robinhoodTestnet } from "./chains";

/**
 * Wagmi configuration.
 *
 * Only the `injected` connector, which is EIP-6963 aware: it discovers every
 * browser wallet extension the user has installed (MetaMask, Rabby, Brave,
 * Coinbase, Phantom, …) by listening for `eip6963:announceProvider`, and
 * exposes each as its own connector.
 *
 * WHY NOT RAINBOWKIT / WALLETCONNECT
 * RainbowKit's barrel export statically pulls in the whole connector zoo —
 * @walletconnect/*, @metamask/sdk, @reown/appkit, @coinbase/cdp-sdk and the
 * @x402 payment adapters. That chain accounted for every one of the 23 npm
 * advisories this project was carrying (including 2 high, via `axios` and
 * `ws`), forced a webpack workaround for modules that are never executed, and
 * added roughly 200 kB to the bundle — all for wallet paths that a Robinhood
 * Chain user does not need, since the audience is on a browser extension.
 *
 * Dropping it took the dependency tree to **0 vulnerabilities** and is what the
 * design handoff specified in the first place: a bespoke EIP-6963 modal.
 *
 * If mobile-wallet QR connection is wanted later, add `walletConnect()` from
 * `wagmi/connectors` behind an env check — but note it reintroduces that
 * dependency chain.
 */
export const config = createConfig({
  chains: [robinhood, robinhoodTestnet],
  connectors: [
    injected({
      shimDisconnect: true
    })
  ],
  // Cookie storage so the connected state survives SSR hydration without a
  // flash of "Connect wallet" on every navigation.
  storage: createStorage({ storage: cookieStorage }),
  transports: {
    [robinhood.id]: http(),
    [robinhoodTestnet.id]: http()
  },
  ssr: true
});

declare module "wagmi" {
  interface Register {
    config: typeof config;
  }
}
