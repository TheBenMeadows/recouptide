// End-to-end run on BNB Smart Chain testnet (chain 97) through the Zama testnet relayer.
//
//   node e2e/run.mjs            full run on BSC testnet: deploy, register, fund, check, payment 1,
//                               table change and its check, payment 2, claims, withdrawal, close,
//                               decryptions; writes deploy/bsc-testnet.json, and
//                               web/deployment.json when every figure matches
//   node e2e/run.mjs --fork     dry run on a local anvil fork of BSC testnet (RPC_URL=http://127.0.0.1:8545):
//                               real input proofs and HCU caps, but no decryption, because the
//                               Zama coprocessors and KMS never see a local fork
//
// Keys come from $KEYS (default ../keys/keys.json), written by e2e/keys.mjs; they are throwaway
// testnet keys and never printed. Amounts are cUSDCMock base units (6 decimals).
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { createPublicClient, createWalletClient, http, parseAbi } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { bscTestnet as viemBsc } from "viem/chains";
import { ZamaSDK, memoryStorage } from "@zama-fhe/sdk";
import { createConfig } from "@zama-fhe/sdk/viem";
import { node } from "@zama-fhe/sdk/node";
import { bscTestnet } from "@zama-fhe/sdk/chains";
import { expected } from "./expected.mjs";

const FORK = process.argv.includes("--fork");
const RPC = process.env.RPC_URL ?? "https://bsc-testnet.bnbchain.org";
const CUSDC = "0xbD875FBC6048461f703691793049Da082CeF9e78"; // cUSDCMock, Zama registry
const USDC = "0xF468c93b4F9c5Fc72698d0674B7C5c61ceD124DC"; // its underlying USDCMock
const T = 1_000_000n;

// the worked example of the README
const SPLITS = { artist: 5000n, producer: 3000n, writer: 2000n }; // table A, for payment 1
const SPLITS_B = { artist: 5000n, producer: 2000n, writer: 3000n }; // table B, for payment 2
const RATE = 10_000n; // 100% of the artist's earnings repay the advance
const ADVANCE = 1000n * T;
const PAYMENTS = [1500n * T, 2000n * T];
// the open catalogue: advance 400, payment 900, then eight table changes each followed by a payment of
// 50, then one artist claim that folds all eight finished tables at once (the costliest claim)
const C2 = { X: { artist: 4000n, producer: 3500n, writer: 2500n }, Y: { artist: 4000n, producer: 2500n, writer: 3500n } };
const C2_ADVANCE = 400n * T;
const C2_FIRST = 900n * T;
const C2_EACH = 50n * T;
const C2_CHANGES = 8;
// wrapped well before any use, round, and far above what is spent, so no wrap reveals an amount
const WRAP = { label: 50_000n * T, payer: 100_000n * T };

const keys = JSON.parse(readFileSync(process.env.KEYS ?? "../keys/keys.json", "utf8"));
const chain = { ...viemBsc, rpcUrls: { default: { http: [RPC] } } };
const pub = createPublicClient({ chain, transport: http(RPC) });
const art = JSON.parse(readFileSync("out/Recouptide.sol/Recouptide.json", "utf8"));
const W_ABI = art.abi;
const ERC20 = parseAbi([
  "function mint(address to, uint256 amount)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function balanceOf(address) view returns (uint256)",
]);
const C7984 = parseAbi([
  "function setOperator(address operator, uint48 until)",
  "function wrap(address to, uint256 amount)",
  "function confidentialBalanceOf(address) view returns (bytes32)",
]);

const log = { network: FORK ? "anvil fork of bsc testnet" : "bsc testnet (97)", started: new Date().toISOString(), txs: [] };
const party = {};
for (const name of ["label", "artist", "producer", "writer", "payer"]) {
  const account = privateKeyToAccount(keys[name]);
  const wallet = createWalletClient({ account, chain, transport: http(RPC) });
  party[name] = { name, account, wallet, address: account.address };
}
log.parties = Object.fromEntries(Object.values(party).map((p) => [p.name, p.address]));

function sdkFor(p) {
  if (!p.sdk) {
    const fhe = { ...bscTestnet, network: RPC };
    p.sdk = new ZamaSDK(
      createConfig({
        chains: [fhe],
        publicClient: pub,
        walletClient: p.wallet,
        storage: memoryStorage,
        relayers: { [fhe.id]: node() },
        telemetry: "off",
      }),
    );
  }
  return p.sdk;
}

async function send(p, what, req) {
  const hash = await p.wallet.writeContract({ ...req, account: p.account, chain });
  const r = await pub.waitForTransactionReceipt({ hash, timeout: 180_000 });
  log.txs.push({ what, from: p.name, hash, status: r.status, gasUsed: r.gasUsed.toString(), gasPriceWei: (r.effectiveGasPrice ?? 0n).toString(), block: r.blockNumber.toString() });
  console.log(`${r.status === "success" ? "ok  " : "FAIL"} ${what} gas=${r.gasUsed} ${hash}`);
  if (r.status !== "success") throw new Error(`${what} reverted`);
  return r;
}

async function encrypt(p, contractAddress, values) {
  return sdkFor(p).encrypt({ values, contractAddress, userAddress: p.address });
}

/** decryption becomes possible some time after the transaction is mined: retry */
async function retry(what, fn, tries = 60) {
  for (let i = 1; ; i++) {
    try {
      return await fn();
    } catch (e) {
      if (i >= tries) throw new Error(`${what}: ${e.message}`);
      await new Promise((r) => setTimeout(r, 6000));
    }
  }
}

async function userDecrypt(p, W, handle) {
  return retry(`decrypt as ${p.name}`, async () => {
    const out = await sdkFor(p).decryption.decryptValues([{ encryptedValue: handle, contractAddress: W }]);
    return BigInt(out[handle]);
  });
}

async function mustNotDecrypt(p, W, handle, what) {
  try {
    await sdkFor(p).decryption.decryptValues([{ encryptedValue: handle, contractAddress: W }]);
    return { what, reader: p.name, refused: false };
  } catch (e) {
    return { what, reader: p.name, refused: true, error: String(e.message).slice(0, 120) };
  }
}

const ZERO_HANDLE = "0x" + "0".repeat(64);
const read = (W, functionName, args) => pub.readContract({ address: W, abi: W_ABI, functionName, args });

async function main() {
  const { label, artist, producer, writer, payer } = party;
  if (FORK) {
    for (const p of Object.values(party)) {
      await pub.request({ method: "anvil_setBalance", params: [p.address, "0x8AC7230489E80000"] }); // 10 test BNB on the fork only
    }
  } else {
    // only the label key is funded from outside; it passes gas money to the other four
    const GAS_EACH = BigInt(process.env.GAS_EACH_WEI ?? "4000000000000000"); // 0.004 tBNB
    for (const p of [artist, producer, writer, payer]) {
      if ((await pub.getBalance({ address: p.address })) >= GAS_EACH) continue;
      const hash = await label.wallet.sendTransaction({ to: p.address, value: GAS_EACH, account: label.account, chain });
      const r = await pub.waitForTransactionReceipt({ hash, timeout: 180_000 });
      log.txs.push({ what: `gas to ${p.name}`, from: "label", hash, status: r.status, gasUsed: r.gasUsed.toString(), gasPriceWei: (r.effectiveGasPrice ?? 0n).toString(), block: r.blockNumber.toString() });
    }
  }

  // 0. the payees' cUSDC balances before the run (keys can be reused from an earlier run)
  log.startBalances = {};
  for (const p of [artist, producer, writer]) {
    const h = await pub.readContract({ address: CUSDC, abi: C7984, functionName: "confidentialBalanceOf", args: [p.address] });
    log.startBalances[p.name] = h === ZERO_HANDLE ? 0n : await userDecrypt(p, CUSDC, h);
  }

  // 1. deploy
  const dh = await label.wallet.deployContract({ abi: W_ABI, bytecode: art.bytecode.object, args: [CUSDC], account: label.account, chain });
  const dr = await pub.waitForTransactionReceipt({ hash: dh, timeout: 180_000 });
  const W = dr.contractAddress;
  log.ledger = W;
  log.txs.push({ what: "deploy Recouptide", from: "label", hash: dh, status: dr.status, gasUsed: dr.gasUsed.toString(), gasPriceWei: (dr.effectiveGasPrice ?? 0n).toString(), block: dr.blockNumber.toString() });
  console.log(`ok   deploy ${W} gas=${dr.gasUsed} ${dh}`);

  // 2. test dollars: round amounts, wrapped before anything else and far above what is used; the rest
  //    stays in the wallets, so no mint or wrap matches a confidential amount
  const until = Math.floor(Date.now() / 1000) + 30 * 86400;
  for (const p of [label, payer]) {
    const amount = WRAP[p.name];
    await send(p, `mint USDCMock to ${p.name}`, { address: USDC, abi: ERC20, functionName: "mint", args: [p.address, amount] });
    await send(p, `approve wrapper (${p.name})`, { address: USDC, abi: ERC20, functionName: "approve", args: [CUSDC, amount] });
    await send(p, `wrap into cUSDCMock (${p.name})`, { address: CUSDC, abi: C7984, functionName: "wrap", args: [p.address, amount] });
    await send(p, `setOperator ledger (${p.name})`, { address: CUSDC, abi: C7984, functionName: "setOperator", args: [W, until] });
  }

  // 3. register: three encrypted splits and the rate under one proof
  const reg = await encrypt(label, W, [
    { value: SPLITS.artist, type: "euint16" },
    { value: SPLITS.producer, type: "euint16" },
    { value: SPLITS.writer, type: "euint16" },
    { value: RATE, type: "euint64" },
  ]);
  const ev = reg.encryptedValues;
  await send(label, "register catalogue", {
    address: W, abi: W_ABI, functionName: "register",
    args: [artist.address, [artist.address, producer.address, writer.address], [ev[0], ev[1], ev[2]], ev[3], reg.inputProof],
  });
  const id = 1n;

  // 4. fund the advance (allowed at any time; done before the first payment here)
  const adv = await encrypt(label, W, [{ value: ADVANCE, type: "euint64" }]);
  await send(label, "fund advance to artist", { address: W, abi: W_ABI, functionName: "fundAdvance", args: [id, adv.encryptedValues[0], adv.inputProof] });

  if (FORK) {
    log.note = "fork dry run stops here: confirmCheck needs a KMS-signed public decryption, which a fork cannot get";
    return;
  }

  // 5. the split check: public decryption of one bit, then the KMS proof goes on chain
  log.checks_onchain = [];
  async function confirmTable(what, cat = id) {
    const vh = await read(W, "validityHandle", [cat]);
    const pubd = await retry(`public decrypt of ${what}`, () => sdkFor(payer).decryption.decryptPublicValues([vh]));
    const valid = Boolean(pubd.clearValues[vh]);
    log.checks_onchain.push({ what, handle: vh, valid });
    if (!valid) throw new Error(`${what} failed its check`);
    await send(payer, `confirm ${what} (anyone may)`, { address: W, abi: W_ABI, functionName: "confirmCheck", args: [cat, valid, pubd.decryptionProof] });
  }
  await confirmTable("split table A");

  // 6. payment 1 under table A, a table change and its check, payment 2 under table B: the two
  //    payments straddle the point where the advance clears
  const payIn = async (i, amount, cat = id) => {
    const e = await encrypt(payer, W, [{ value: amount, type: "euint64" }]);
    await send(payer, `payment ${i}${cat === id ? "" : ` (catalogue ${cat})`}`, { address: W, abi: W_ABI, functionName: "pay", args: [cat, e.encryptedValues[0], e.inputProof] });
  };
  await payIn(1, PAYMENTS[0]);
  const tb = await encrypt(label, W, [
    { value: SPLITS_B.artist, type: "euint16" },
    { value: SPLITS_B.producer, type: "euint16" },
    { value: SPLITS_B.writer, type: "euint16" },
  ]);
  await send(label, "change split table to B", { address: W, abi: W_ABI, functionName: "updateSplits", args: [id, [], tb.encryptedValues, tb.inputProof] });
  await confirmTable("split table B");
  await payIn(2, PAYMENTS[1]);

  // 7. claims, the label's withdrawal, close
  for (const p of [artist, producer, writer]) {
    await send(p, `claim (${p.name})`, { address: W, abi: W_ABI, functionName: "claim", args: [id] });
  }
  await send(label, "label withdraws recouped", { address: W, abi: W_ABI, functionName: "claimRecouped", args: [id] });
  await send(label, "close catalogue", { address: W, abi: W_ABI, functionName: "close", args: [id] });

  // 7b. catalogue 2, left open: eight table changes, then the costliest claim on the live token
  const id2 = 2n;
  const table = (t) => [{ value: t.artist, type: "euint16" }, { value: t.producer, type: "euint16" }, { value: t.writer, type: "euint16" }];
  const reg2 = await encrypt(label, W, [...table(C2.X), { value: RATE, type: "euint64" }]);
  await send(label, "register catalogue 2", {
    address: W, abi: W_ABI, functionName: "register",
    args: [artist.address, [artist.address, producer.address, writer.address], reg2.encryptedValues.slice(0, 3), reg2.encryptedValues[3], reg2.inputProof],
  });
  const adv2 = await encrypt(label, W, [{ value: C2_ADVANCE, type: "euint64" }]);
  await send(label, "fund advance (catalogue 2)", { address: W, abi: W_ABI, functionName: "fundAdvance", args: [id2, adv2.encryptedValues[0], adv2.inputProof] });
  await confirmTable("catalogue 2 table 1", id2);
  const c2payments = [{ amount: C2_FIRST, splits: C2.X }];
  await payIn(1, C2_FIRST, id2);
  for (let k = 0; k < C2_CHANGES; k++) {
    const t = k % 2 === 0 ? C2.Y : C2.X;
    const e = await encrypt(label, W, table(t));
    await send(label, `catalogue 2 table change ${k + 1}`, { address: W, abi: W_ABI, functionName: "updateSplits", args: [id2, [], e.encryptedValues, e.inputProof] });
    await confirmTable(`catalogue 2 table ${k + 2}`, id2);
    await payIn(k + 2, C2_EACH, id2);
    c2payments.push({ amount: C2_EACH, splits: t });
  }
  const [seenBefore, versionBefore] = await read(W, "cursor", [id2, artist.address]);
  await send(artist, "claim, catalogue 2 (artist: 8 tables folded, recoupment, in one call)", { address: W, abi: W_ABI, functionName: "claim", args: [id2] });
  const [seenAfter] = await read(W, "cursor", [id2, artist.address]);
  log.worstClaim = { seenBefore, versionBefore, seenAfter };
  await send(producer, "claim, catalogue 2 (producer)", { address: W, abi: W_ABI, functionName: "claim", args: [id2] });
  await send(writer, "refresh, catalogue 2 (writer: left unclaimed)", { address: W, abi: W_ABI, functionName: "refresh", args: [id2] });

  // 8. each party decrypts its own figures
  const got = { payees: {} };
  for (const p of [artist, producer, writer]) {
    const [split, entitled, credited, lastClaim] = await read(W, "payeeHandles", [id, p.address]);
    got.payees[p.name] = {
      split: await userDecrypt(p, W, split),
      entitled: await userDecrypt(p, W, entitled),
      credited: await userDecrypt(p, W, credited),
      walletBalance: await userDecrypt(p, CUSDC, await pub.readContract({ address: CUSDC, abi: C7984, functionName: "confidentialBalanceOf", args: [p.address] })),
    };
  }
  const deal = await read(W, "dealHandles", [id]);
  got.label = {
    remaining: await userDecrypt(label, W, deal.remaining),
    recouped: await userDecrypt(label, W, deal.recouped),
    labelPaid: await userDecrypt(label, W, deal.labelPaid),
    grossIn: await userDecrypt(label, W, deal.grossIn),
    pendingNet: await userDecrypt(label, W, deal.pendingNet),
    dust: await userDecrypt(label, W, deal.dust),
  };
  got.artistSeesRemaining = await userDecrypt(artist, W, deal.remaining);

  // 9. parties that must not read: each attempt must be refused by the KMS
  const [artistSplit] = await read(W, "payeeHandles", [id, artist.address]);
  log.refusals = [
    await mustNotDecrypt(producer, W, artistSplit, "artist's split"),
    await mustNotDecrypt(writer, W, deal.remaining, "remaining advance"),
    await mustNotDecrypt(payer, W, deal.grossIn, "total paid in"),
    await mustNotDecrypt(artist, W, deal.grossIn, "total paid in"),
  ];

  // 10. compare with the independent plain calculation
  const want = expected({ rate: RATE, advance: ADVANCE, payments: [{ amount: PAYMENTS[0], splits: SPLITS }, { amount: PAYMENTS[1], splits: SPLITS_B }] });
  log.expected = want;
  log.decrypted = got;
  const checks = [];
  const eq = (what, a, b) => checks.push({ what, got: a.toString(), want: b.toString(), ok: a === b });
  for (const n of Object.keys(SPLITS)) {
    eq(`${n} split (table B)`, got.payees[n].split, SPLITS_B[n]);
    eq(`${n} total owed`, got.payees[n].entitled, want.payees[n]);
    eq(`${n} paid out`, got.payees[n].credited, want.payees[n]);
  }
  eq("remaining advance (label)", got.label.remaining, want.remaining);
  eq("remaining advance (artist)", got.artistSeesRemaining, want.remaining);
  eq("recouped", got.label.recouped, want.recouped);
  eq("label withdrew", got.label.labelPaid, want.recouped);
  eq("total paid in", got.label.grossIn, want.gross);
  eq("rounding remainder", got.label.pendingNet, 0n); // handed to the label at close
  eq("remainder handed to the label at close", got.label.dust, want.remainder);
  const [, , status] = await read(W, "catalogue", [id]);
  eq("catalogue closed", BigInt(status), 4n);
  const want2 = expected({ rate: RATE, advance: C2_ADVANCE, payments: c2payments });
  log.expected2 = want2;
  const d2 = {};
  for (const p of [artist, producer, writer]) {
    const [, entitled, credited] = await read(W, "payeeHandles", [id2, p.address]);
    d2[p.name] = { entitled: await userDecrypt(p, W, entitled), credited: credited === ZERO_HANDLE ? 0n : await userDecrypt(p, W, credited) };
  }
  const deal2 = await read(W, "dealHandles", [id2]);
  d2.recouped = await userDecrypt(label, W, deal2.recouped);
  d2.grossIn = await userDecrypt(label, W, deal2.grossIn);
  log.decrypted2 = d2;
  eq("catalogue 2: artist claim folded all eight tables in one call", BigInt(log.worstClaim.seenAfter), BigInt(log.worstClaim.versionBefore));
  eq("catalogue 2: artist owed", d2.artist.entitled, want2.payees.artist);
  eq("catalogue 2: artist paid", d2.artist.credited, want2.payees.artist);
  eq("catalogue 2: producer owed and paid", d2.producer.credited, want2.payees.producer);
  eq("catalogue 2: writer owed (left unclaimed)", d2.writer.entitled, want2.payees.writer);
  eq("catalogue 2: writer paid so far", d2.writer.credited, 0n);
  eq("catalogue 2: recouped", d2.recouped, want2.recouped);
  eq("catalogue 2: total paid in", d2.grossIn, want2.gross);
  // each payee's cUSDC wallet: both catalogues' payouts, and both advances for the artist
  const sb = log.startBalances;
  eq("artist wallet balance, change during the run", got.payees.artist.walletBalance - sb.artist, want.payees.artist + ADVANCE + C2_ADVANCE + want2.payees.artist);
  eq("producer wallet balance, change during the run", got.payees.producer.walletBalance - sb.producer, want.payees.producer + want2.payees.producer);
  eq("writer wallet balance, change during the run", got.payees.writer.walletBalance - sb.writer, want.payees.writer);
  // every confidential figure of the run, for e2e/leak-check.mjs to look for on the public chain
  log.confidential = {
    money: {
      "catalogue 1 advance": ADVANCE, "catalogue 1 payment 1": PAYMENTS[0], "catalogue 1 payment 2": PAYMENTS[1],
      "catalogue 1 total paid in": want.gross, "catalogue 1 recouped": want.recouped,
      ...Object.fromEntries(Object.entries(want.payees).map(([n, v]) => [`catalogue 1 ${n} paid`, v])),
      ...Object.fromEntries(Object.entries(want.earned).map(([n, v]) => [`catalogue 1 ${n} earned`, v])),
      "catalogue 2 advance": C2_ADVANCE, "catalogue 2 first payment": C2_FIRST, "catalogue 2 later payments": C2_EACH,
      "catalogue 2 total paid in": want2.gross, "catalogue 2 recouped": want2.recouped,
      ...Object.fromEntries(Object.entries(want2.payees).map(([n, v]) => [`catalogue 2 ${n} owed`, v])),
      ...Object.fromEntries(Object.entries(want2.earned).map(([n, v]) => [`catalogue 2 ${n} earned`, v])),
    },
    shares: {
      rate: RATE,
      ...Object.fromEntries(Object.entries(SPLITS).map(([n, v]) => [`table A ${n}`, v])),
      ...Object.fromEntries(Object.entries(SPLITS_B).map(([n, v]) => [`table B ${n}`, v])),
      ...Object.fromEntries(Object.entries(C2.X).map(([n, v]) => [`catalogue 2 table X ${n}`, v])),
      ...Object.fromEntries(Object.entries(C2.Y).map(([n, v]) => [`catalogue 2 table Y ${n}`, v])),
    },
  };
  const [, , status2] = await read(W, "catalogue", [id2]);
  eq("catalogue 2 still open", BigInt(status2), 2n);
  for (const r of log.refusals) checks.push({ what: `${r.reader} reading ${r.what}`, got: r.refused ? "refused" : "READ", want: "refused", ok: r.refused });
  log.checks = checks;
  log.allMatch = checks.every((c) => c.ok);
  for (const c of checks) console.log(`${c.ok ? "match" : "DIFF "} ${c.what}: ${c.got} (want ${c.want})`);
}

main()
  .catch((e) => {
    log.error = String(e.stack ?? e);
    console.error(e);
    process.exitCode = 1;
  })
  .finally(() => {
    log.finished = new Date().toISOString();
    log.totalGas = log.txs.reduce((a, t) => a + BigInt(t.gasUsed), 0n).toString();
    log.totalFeeWei = log.txs.reduce((a, t) => a + BigInt(t.gasUsed) * BigInt(t.gasPriceWei ?? 0), 0n).toString();
    mkdirSync("deploy", { recursive: true });
    writeFileSync(FORK ? "deploy/fork-dry-run.json" : "deploy/bsc-testnet.json", JSON.stringify(log, (k, v) => (typeof v === "bigint" ? v.toString() : v), 2));
    if (!FORK && log.allMatch && log.ledger) {
      writeFileSync("web/deployment.json", JSON.stringify({
        network: "bsc testnet (97)", explorer: "https://testnet.bscscan.com", ledger: log.ledger, token: CUSDC,
        catalogues: [{ id: 1, note: "worked example, closed" }, { id: 2, note: "open: payments made, the writer's share unclaimed" }],
        txs: log.txs.map((t) => ({ what: t.what, from: t.from, hash: t.hash })), results: "deploy/bsc-testnet.json",
      }, null, 2) + "\n");
    }
    for (const p of Object.values(party)) p.sdk?.terminate?.();
    // the SDK's relayer client keeps sockets open; the run is over
    setTimeout(() => process.exit(process.exitCode ?? 0), 500);
  });
