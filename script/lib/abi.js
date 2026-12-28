/**
 * abi.js — the minimum ABI surface the launch scripts need, with no deps.
 *
 * Function selectors are derived from a real keccak-256 rather than being
 * hardcoded, so a typo in a signature string produces a call that fails loudly
 * instead of one that quietly hits the wrong function.
 */

// ---- keccak-256 -------------------------------------------------------------
const RC = [
  0x0000000000000001n, 0x0000000000008082n, 0x800000000000808an, 0x8000000080008000n,
  0x000000000000808bn, 0x0000000080000001n, 0x8000000080008081n, 0x8000000000008009n,
  0x000000000000008an, 0x0000000000000088n, 0x0000000080008009n, 0x000000008000000an,
  0x000000008000808bn, 0x800000000000008bn, 0x8000000000008089n, 0x8000000000008003n,
  0x8000000000008002n, 0x8000000000000080n, 0x000000000000800an, 0x800000008000000an,
  0x8000000080008081n, 0x8000000000008080n, 0x0000000080000001n, 0x8000000080008008n
];
const ROT = [
  [0, 36, 3, 41, 18], [1, 44, 10, 45, 2], [62, 6, 43, 15, 61],
  [28, 55, 25, 21, 56], [27, 20, 39, 8, 14]
];
const M64 = (1n << 64n) - 1n;
const rotl = (x, n) => (n === 0n ? x : ((x << n) | (x >> (64n - n))) & M64);

function keccakF(S) {
  for (let round = 0; round < 24; round++) {
    const B = new Array(5);
    for (let x = 0; x < 5; x++) B[x] = S[x][0] ^ S[x][1] ^ S[x][2] ^ S[x][3] ^ S[x][4];
    for (let x = 0; x < 5; x++) {
      const D = B[(x + 4) % 5] ^ rotl(B[(x + 1) % 5], 1n);
      for (let y = 0; y < 5; y++) S[x][y] ^= D;
    }
    const T = Array.from({ length: 5 }, () => new Array(5).fill(0n));
    for (let x = 0; x < 5; x++)
      for (let y = 0; y < 5; y++)
        T[y][(2 * x + 3 * y) % 5] = rotl(S[x][y], BigInt(ROT[x][y]));
    for (let x = 0; x < 5; x++)
      for (let y = 0; y < 5; y++)
        S[x][y] = T[x][y] ^ (~T[(x + 1) % 5][y] & M64 & T[(x + 2) % 5][y]);
    S[0][0] ^= RC[round];
  }
  return S;
}

function keccak256(bytes) {
  const rate = 136;
  const padded = new Uint8Array(Math.ceil((bytes.length + 1) / rate) * rate);
  padded.set(bytes);
  padded[bytes.length] = 0x01;
  padded[padded.length - 1] |= 0x80;

  const S = Array.from({ length: 5 }, () => new Array(5).fill(0n));
  for (let off = 0; off < padded.length; off += rate) {
    for (let i = 0; i < rate / 8; i++) {
      let lane = 0n;
      for (let b = 7; b >= 0; b--) lane = (lane << 8n) | BigInt(padded[off + i * 8 + b]);
      S[i % 5][Math.floor(i / 5)] ^= lane;
    }
    keccakF(S);
  }
  const out = new Uint8Array(32);
  for (let i = 0; i < 4; i++) {
    let lane = S[i % 5][Math.floor(i / 5)];
    for (let b = 0; b < 8; b++) { out[i * 8 + b] = Number(lane & 0xffn); lane >>= 8n; }
  }
  return out;
}

/** 4-byte function selector for a canonical signature, e.g. "balanceOf(address)". */
function selector(sig) {
  return "0x" + Buffer.from(keccak256(Buffer.from(sig, "utf8")).slice(0, 4)).toString("hex");
}

// ---- encoding / decoding ----------------------------------------------------
const padAddr = (a) => a.toLowerCase().replace(/^0x/, "").padStart(64, "0");
const padUint = (n) => BigInt(n).toString(16).padStart(64, "0");

const decodeUint = (hex) => BigInt(!hex || hex === "0x" ? "0x0" : hex);
const decodeBool = (hex) => decodeUint(hex) === 1n;
const decodeAddr = (hex) => "0x" + hex.replace(/^0x/, "").slice(24);

function decodeString(hex) {
  const d = hex.replace(/^0x/, "");
  if (d.length <= 64) return "";
  const len = parseInt(d.slice(64, 128), 16);
  return Buffer.from(d.slice(128, 128 + len * 2), "hex").toString("utf8");
}

/** Decode a fixed-size tuple of uint/int words into an array of BigInt. */
function decodeWords(hex, count) {
  const d = hex.replace(/^0x/, "");
  const out = [];
  for (let i = 0; i < count; i++) out.push(BigInt("0x" + d.slice(i * 64, (i + 1) * 64)));
  return out;
}

/** Reinterpret an unsigned 256-bit word as a signed int256. */
function asInt256(v) {
  return v >= 1n << 255n ? v - (1n << 256n) : v;
}

// ---- JSON-RPC ---------------------------------------------------------------
function makeClient(rpcUrl) {
  let id = 0;
  async function rpc(method, params) {
    const res = await fetch(rpcUrl, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params })
    });
    const j = await res.json();
    if (j.error) throw new Error(j.error.message);
    return j.result;
  }

  /** eth_call that throws on revert. */
  async function call(to, sig, args = "") {
    return rpc("eth_call", [{ to, data: selector(sig) + args }, "latest"]);
  }

  /** eth_call that returns { data } or { error } instead of throwing. */
  async function tryCall(to, sig, args = "") {
    try {
      return { data: await call(to, sig, args) };
    } catch (e) {
      return { error: e.message };
    }
  }

  return { rpc, call, tryCall };
}

module.exports = {
  keccak256, selector,
  padAddr, padUint,
  decodeUint, decodeBool, decodeAddr, decodeString, decodeWords, asInt256,
  makeClient
};
