// What an outsider can read from the chain about the testnet run, checked against the run's
// confidential figures. For every transaction in deploy/bsc-testnet.json it fetches the transaction
// and its receipt from a public RPC, splits the calldata (after the selector), every log's topics and
// every log's data into 32-byte words, and looks for each confidential amount and share, in base
// units and in whole tokens, and for every sum of two or three confidential amounts. It also lists
// every plaintext amount the run put on chain (mints, approvals, wraps) and checks none of them is a
// confidential figure or a sum of them.
// Zama's FHEVM executor logs every FHE operation together with its plaintext scalar operand. In this
// contract every scalar operand is a constant of its public code (10,000 basis points, 0, and the
// recoupment bound), so a match on one of those, in an executor log, is reported as explained: it
// would appear whatever the confidential values were. Any other match fails the check.
//   node e2e/leak-check.mjs            writes deploy/leak-check.txt and exits 1 on any unexplained match
import { readFileSync, writeFileSync } from "node:fs";
import { createPublicClient, http, decodeFunctionData, parseAbi } from "viem";
import { bscTestnet } from "viem/chains";

const RPC = process.env.RPC_URL ?? "https://bsc-testnet-rpc.publicnode.com";
const run = JSON.parse(readFileSync("deploy/bsc-testnet.json", "utf8"));
const pub = createPublicClient({ chain: bscTestnet, transport: http(RPC) });
const T = 1_000_000n;

const money = Object.entries(run.confidential.money).map(([k, v]) => [k, BigInt(v)]);
const shares = Object.entries(run.confidential.shares).map(([k, v]) => [k, BigInt(v)]);
const targets = new Map(); // value -> description
const add = (v, what) => { if (v > 0n && !targets.has(v)) targets.set(v, what); };
for (const [k, v] of money) {
  add(v, k);
  if (v % T === 0n) add(v / T, `${k} in whole tokens`);
}
for (const [k, v] of shares) add(v, k);
const amounts = [...new Set(money.map(([, v]) => v))];
for (let i = 0; i < amounts.length; i++) {
  for (let j = i + 1; j < amounts.length; j++) {
    add(amounts[i] + amounts[j], "a sum of two confidential amounts");
    for (let k = j + 1; k < amounts.length; k++) add(amounts[i] + amounts[j] + amounts[k], "a sum of three confidential amounts");
  }
}

const plainAbi = parseAbi([
  "function mint(address to, uint256 amount)",
  "function approve(address spender, uint256 amount)",
  "function wrap(address to, uint256 amount)",
]);
const words = (hex) => {
  const h = hex.startsWith("0x") ? hex.slice(2) : hex;
  const out = [];
  for (let i = 0; i + 64 <= h.length; i += 64) out.push(BigInt("0x" + h.slice(i, i + 64)));
  return out;
};

const EXECUTOR = "0x24f6bbcd97e2fe90e43cb9c32b89a9828d8ece08"; // FHEVM executor on chain 97 (Zama docs)
const CODE_CONSTANTS = new Map([
  [10_000n, "BPS, the contract's basis-points constant"],
  [18_446_744_073_709_551_615n / 10_000n, "RECOUP_BOUND, a constant of the contract"],
]);
const explained = [];
const lines = [];
const say = (l) => { lines.push(l); console.log(l); };
const hits = [];
const plaintext = [];
let nWords = 0;
let nLogs = 0;
say(`Leak check of the BSC testnet run (ledger ${run.ledger}), ${run.txs.length} transactions, read through ${RPC} on ${new Date().toISOString()}`);
say(`Looking for ${targets.size} values: ${money.length} confidential amounts (base units and whole tokens), ${shares.length} confidential shares, and their sums of two and three.`);
for (const t of run.txs) {
  const [tx, rc] = await Promise.all([pub.getTransaction({ hash: t.hash }), pub.getTransactionReceipt({ hash: t.hash })]);
  const scan = (label, ws) => {
    for (const w of ws) {
      nWords++;
      if (!targets.has(w)) continue;
      const line = `${t.what} (${t.hash}): ${label} word ${w} equals ${targets.get(w)}`;
      if (label.startsWith(`log ${EXECUTOR}`) && CODE_CONSTANTS.has(w)) explained.push(`${line}; it is ${CODE_CONSTANTS.get(w)}, a scalar operand logged by the FHE executor`);
      else hits.push(line);
    }
  };
  if (tx.value > 0n) scan("value", [tx.value]);
  if (tx.input && tx.input.length > 10 && tx.to) scan("calldata", words("0x" + tx.input.slice(10)));
  try {
    const d = decodeFunctionData({ abi: plainAbi, data: tx.input });
    plaintext.push(`${t.what}: ${d.functionName}(${d.args.map(String).join(", ")})`);
  } catch {}
  for (const lg of rc.logs) {
    nLogs++;
    scan(`log ${lg.address} topic`, lg.topics.slice(1).map((x) => BigInt(x)));
    scan(`log ${lg.address} data`, words(lg.data));
  }
}
say(`Scanned ${nWords} 32-byte words in calldata, values, log topics and log data, from ${nLogs} logs.`);
say("");
say("Plaintext amounts the run put on chain (anyone can read these):");
for (const p of plaintext) say(`  ${p}`);
say("");
if (explained.length) {
  say(`Explained (${explained.length}): words equal to a confidential value that are in fact a constant of the contract's public code, passed to the FHE executor as a scalar operand. They appear whatever the confidential values are:`);
  for (const e of explained) say(`  ${e}`);
  say("");
}
if (hits.length === 0) {
  say("RESULT: no confidential amount, share, or sum of two or three amounts appears anywhere in the run's calldata, values or logs, except as the code constants listed above.");
} else {
  say(`RESULT: ${hits.length} match(es):`);
  for (const h of hits) say(`  ${h}`);
}
writeFileSync("deploy/leak-check.txt", lines.join("\n") + "\n");
process.exit(hits.length ? 1 : 0);
