import { defineChain } from "viem";

/**
 * Robinhood Chain — Arbitrum Orbit L2, ETH gas token.
 *
 * The RPC and explorer hosts here are the real, live ones (verified: mainnet
 * eth_chainId returns 0x1237). An earlier revision used
 * `https://rpc.robinhood.chain` / `https://explorer.robinhood.chain`, which are
 * plausible-looking hostnames that do not resolve — the app could never have
 * connected.
 */
export const robinhood = defineChain({
  id: 4663,
  name: "Robinhood Chain",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: {
    default: {
      http: [process.env.NEXT_PUBLIC_ROBINHOOD_RPC || "https://rpc.mainnet.chain.robinhood.com"]
    }
  },
  blockExplorers: {
    default: {
      name: "Blockscout",
      url: process.env.NEXT_PUBLIC_ROBINHOOD_EXPLORER || "https://robinhoodchain.blockscout.com"
    }
  },
  contracts: {
    multicall3: { address: "0xcA11bde05977b3631167028862bE2a173976CA11" }
  },
  testnet: false
});

export const robinhoodTestnet = defineChain({
  id: 46630,
  name: "Robinhood Chain Testnet",
  nativeCurrency: { name: "Sepolia Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: {
    default: {
      http: [
        process.env.NEXT_PUBLIC_ROBINHOOD_TESTNET_RPC ||
          "https://rpc.testnet.chain.robinhood.com/rpc"
      ]
    }
  },
  blockExplorers: {
    default: {
      name: "Blockscout",
      url:
        process.env.NEXT_PUBLIC_ROBINHOOD_TESTNET_EXPLORER ||
        "https://explorer.testnet.chain.robinhood.com"
    }
  },
  testnet: true
});
