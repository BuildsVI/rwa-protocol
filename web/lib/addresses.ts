// GENERATED FILE — do not edit by hand.
//
// Produced by `node script/sync-frontend.js <chainId>`, which merges:
//   • deployments/<chainId>.json  — written by script/Deploy.s.sol and
//     script/BootstrapLP.s.sol during the launch
//   • script/addresses.js         — the external, on-chain-verified addresses
//
// Re-run after every deploy. Editing this file directly will be overwritten.
//
// Last synced: chain 4663 (no deployment record yet — protocol addresses are zero)

export type Address = `0x${string}`;

export type ProtocolAddresses = {
  rwax: Address; usdr: Address; sUSDR: Address; treasury: Address;
  navOracle: Address; buffer: Address; yieldAdapter: Address;
  stockBasketAdapter: Address; yieldDistributor: Address;
  pegController: Address; juniorATM: Address; strategicReserve: Address;
  feeSplitter: Address; staking: Address; liquidityManager: Address;
  issuer: Address; zapper: Address; usdrZapper: Address; twapProvider: Address;
};

export type ExternalAddresses = {
  usdg: Address; weth: Address; usdgUsdFeed: Address; ethUsdFeed: Address;
  uniswapFactory: Address; uniswapRouter: Address; uniswapQuoter: Address;
  uniswapNPM: Address;
};

export type BasketEntry = {
  ticker: string; name: string; targetWeightBps: number;
  token: Address; feed: Address; feeTier: number;
};

export type ChainConfig = {
  chainId: number;
  name: string;
  explorer: string;
  /** False until the launch has actually run for this chain. */
  deployed: boolean;
  protocol: ProtocolAddresses;
  external: ExternalAddresses;
  pool: { rwaxUsdg: Address; tokenId: string; feeTier: number };
  basket: BasketEntry[];
};

export const CHAINS: Record<number, ChainConfig> = {
  "4663": {
    "chainId": 4663,
    "name": "Robinhood Chain",
    "explorer": "https://robinhoodchain.blockscout.com",
    "deployed": false,
    "protocol": {
      "rwax": "0x0000000000000000000000000000000000000000",
      "usdr": "0x0000000000000000000000000000000000000000",
      "sUSDR": "0x0000000000000000000000000000000000000000",
      "treasury": "0x0000000000000000000000000000000000000000",
      "navOracle": "0x0000000000000000000000000000000000000000",
      "buffer": "0x0000000000000000000000000000000000000000",
      "yieldAdapter": "0x0000000000000000000000000000000000000000",
      "stockBasketAdapter": "0x0000000000000000000000000000000000000000",
      "yieldDistributor": "0x0000000000000000000000000000000000000000",
      "pegController": "0x0000000000000000000000000000000000000000",
      "juniorATM": "0x0000000000000000000000000000000000000000",
      "strategicReserve": "0x0000000000000000000000000000000000000000",
      "feeSplitter": "0x0000000000000000000000000000000000000000",
      "staking": "0x0000000000000000000000000000000000000000",
      "liquidityManager": "0x0000000000000000000000000000000000000000",
      "issuer": "0x0000000000000000000000000000000000000000",
      "zapper": "0x0000000000000000000000000000000000000000",
      "usdrZapper": "0x0000000000000000000000000000000000000000",
      "twapProvider": "0x0000000000000000000000000000000000000000"
    },
    "external": {
      "usdg": "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
      "weth": "0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73",
      "usdgUsdFeed": "0x61B7e5650328764B076A108EFF5fa7282a1B9aD2",
      "ethUsdFeed": "0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9",
      "uniswapFactory": "0x1F7d7550B1b028f7571E69A784071F0205FD2EfA",
      "uniswapRouter": "0xCaf681a66D020601342297493863E78C959E5cb2",
      "uniswapQuoter": "0x33e885ed0EC9BF04eCFb19341582AADCB4C8a9e7",
      "uniswapNPM": "0x73991a25C818Bf1f1128dEAaB1492D45638DE0D3"
    },
    "pool": {
      "rwaxUsdg": "0x0000000000000000000000000000000000000000",
      "tokenId": "0",
      "feeTier": 3000
    },
    "basket": [
      {
        "ticker": "SPY",
        "name": "S&P 500 ETF",
        "targetWeightBps": 2200,
        "token": "0x117cc2133c37B721F49dE2A7a74833232B3B4C0C",
        "feed": "0x319724394D3A0e3669269846abE664Cd621f9f6A",
        "feeTier": 3000
      },
      {
        "ticker": "QQQ",
        "name": "Nasdaq-100 ETF",
        "targetWeightBps": 1600,
        "token": "0xD5f3879160bc7c32ebb4dC785F8a4F505888de68",
        "feed": "0x80901d846d5D7B030F26B480776EE3b29374C2ae",
        "feeTier": 3000
      },
      {
        "ticker": "AAPL",
        "name": "Apple",
        "targetWeightBps": 1200,
        "token": "0xaF3D76f1834A1d425780943C99Ea8A608f8a93f9",
        "feed": "0x6B22A786bAa607d76728168703a39Ea9C99f2cD0",
        "feeTier": 3000
      },
      {
        "ticker": "NVDA",
        "name": "NVIDIA",
        "targetWeightBps": 1200,
        "token": "0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC",
        "feed": "0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15",
        "feeTier": 500
      },
      {
        "ticker": "MSFT",
        "name": "Microsoft",
        "targetWeightBps": 1000,
        "token": "0xe93237C50D904957Cf27E7B1133b510C669c2e74",
        "feed": "0x45C3C877C15E6BA2EBB19eA114Ea508d14C1Af2E",
        "feeTier": 3000
      },
      {
        "ticker": "GOOGL",
        "name": "Alphabet",
        "targetWeightBps": 800,
        "token": "0x2e0847E8910a9732eB3fb1bb4b70a580ADAD4FE3",
        "feed": "0xF6f373a037c30F0e5010d854385cA89185AE638b",
        "feeTier": 3000
      },
      {
        "ticker": "TSLA",
        "name": "Tesla",
        "targetWeightBps": 800,
        "token": "0x322F0929c4625eD5bAd873c95208D54E1c003b2d",
        "feed": "0x4A1166a659A55625345e9515b32adECea5547C38",
        "feeTier": 3000
      },
      {
        "ticker": "SLV",
        "name": "iShares Silver",
        "targetWeightBps": 600,
        "token": "0x411eFb0E7f985935DAec3D4C3ebaEa0d0AD7D89f",
        "feed": "0x209b73908e92Ae021826eD79609845451Ecba2ce",
        "feeTier": 10000
      },
      {
        "ticker": "SGOV",
        "name": "0-3M T-Bill ETF",
        "targetWeightBps": 600,
        "token": "0x92FD66527192E3e61d4DDd13322Aa222DE86F9B5",
        "feed": "0xa0DF4ee0fFf975306345875E3548Fcc519577A11",
        "feeTier": 3000
      }
    ]
  },
  "46630": {
    "chainId": 46630,
    "name": "Robinhood Chain Testnet",
    "explorer": "https://explorer.testnet.chain.robinhood.com",
    "deployed": false,
    "protocol": {
      "rwax": "0x0000000000000000000000000000000000000000",
      "usdr": "0x0000000000000000000000000000000000000000",
      "sUSDR": "0x0000000000000000000000000000000000000000",
      "treasury": "0x0000000000000000000000000000000000000000",
      "navOracle": "0x0000000000000000000000000000000000000000",
      "buffer": "0x0000000000000000000000000000000000000000",
      "yieldAdapter": "0x0000000000000000000000000000000000000000",
      "stockBasketAdapter": "0x0000000000000000000000000000000000000000",
      "yieldDistributor": "0x0000000000000000000000000000000000000000",
      "pegController": "0x0000000000000000000000000000000000000000",
      "juniorATM": "0x0000000000000000000000000000000000000000",
      "strategicReserve": "0x0000000000000000000000000000000000000000",
      "feeSplitter": "0x0000000000000000000000000000000000000000",
      "staking": "0x0000000000000000000000000000000000000000",
      "liquidityManager": "0x0000000000000000000000000000000000000000",
      "issuer": "0x0000000000000000000000000000000000000000",
      "zapper": "0x0000000000000000000000000000000000000000",
      "usdrZapper": "0x0000000000000000000000000000000000000000",
      "twapProvider": "0x0000000000000000000000000000000000000000"
    },
    "external": {
      "usdg": "0x0000000000000000000000000000000000000000",
      "weth": "0x0000000000000000000000000000000000000000",
      "usdgUsdFeed": "0x0000000000000000000000000000000000000000",
      "ethUsdFeed": "0x0000000000000000000000000000000000000000",
      "uniswapFactory": "0x0000000000000000000000000000000000000000",
      "uniswapRouter": "0x0000000000000000000000000000000000000000",
      "uniswapQuoter": "0x0000000000000000000000000000000000000000",
      "uniswapNPM": "0x0000000000000000000000000000000000000000"
    },
    "pool": {
      "rwaxUsdg": "0x0000000000000000000000000000000000000000",
      "tokenId": "0",
      "feeTier": 3000
    },
    "basket": [
      {
        "ticker": "SPY",
        "name": "S&P 500 ETF",
        "targetWeightBps": 2200,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "QQQ",
        "name": "Nasdaq-100 ETF",
        "targetWeightBps": 1600,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "AAPL",
        "name": "Apple",
        "targetWeightBps": 1200,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "NVDA",
        "name": "NVIDIA",
        "targetWeightBps": 1200,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "MSFT",
        "name": "Microsoft",
        "targetWeightBps": 1000,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "GOOGL",
        "name": "Alphabet",
        "targetWeightBps": 800,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "TSLA",
        "name": "Tesla",
        "targetWeightBps": 800,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "SLV",
        "name": "iShares Silver",
        "targetWeightBps": 600,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      },
      {
        "ticker": "SGOV",
        "name": "0-3M T-Bill ETF",
        "targetWeightBps": 600,
        "token": "0x0000000000000000000000000000000000000000",
        "feed": "0x0000000000000000000000000000000000000000",
        "feeTier": 3000
      }
    ]
  }
} as unknown as Record<number, ChainConfig>;

export const DEFAULT_CHAIN_ID = 4663;

export function getChain(chainId?: number): ChainConfig {
  return CHAINS[chainId ?? DEFAULT_CHAIN_ID] ?? CHAINS[DEFAULT_CHAIN_ID];
}

export function getAddresses(chainId?: number): ProtocolAddresses {
  return getChain(chainId).protocol;
}

export function getExternal(chainId?: number): ExternalAddresses {
  return getChain(chainId).external;
}

export function getBasket(chainId?: number): BasketEntry[] {
  return getChain(chainId).basket;
}

/** True when the protocol has been deployed to this chain. */
export function isLive(chainId?: number): boolean {
  return getChain(chainId).deployed;
}

export function explorerAddress(chainId: number, addr: string): string {
  return `${getChain(chainId).explorer}/address/${addr}`;
}

export function explorerTx(chainId: number, hash: string): string {
  return `${getChain(chainId).explorer}/tx/${hash}`;
}
