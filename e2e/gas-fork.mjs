// Gas of `register` at several table sizes, on a local anvil fork of BSC testnet, with real input
// proofs from the Zama testnet relayer checked by the chain's own InputVerifier, and each transaction
// sent with BSC's per-transaction cap of 16,777,216 gas as its limit.
//   anvil --fork-url https://bsc-testnet-rpc.publicnode.com --port 18545
//   RPC_URL=http://127.0.0.1:18545 node e2e/gas-fork.mjs        -> deploy/fork-register-gas.json
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { createPublicClient, createWalletClient, http } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { bscTestnet as viemBsc } from "viem/chains";
import { ZamaSDK, memoryStorage } from "@zama-fhe/sdk";
import { createConfig } from "@zama-fhe/sdk/viem";
import { node } from "@zama-fhe/sdk/node";
import { bscTestnet } from "@zama-fhe/sdk/chains";

const RPC = process.env.RPC_URL ?? "http://127.0.0.1:18545";
const CUSDC = "0xbD875FBC6048461f703691793049Da082CeF9e78";
const TX_GAS_CAP = 16_777_216n;
const SIZES = (process.env.SIZES ?? "3,16,32,40").split(",").map(Number);

const keys = JSON.parse(readFileSync(process.env.KEYS ?? "../keys/keys.json", "utf8"));
const chain = { ...viemBsc, rpcUrls: { default: { http: [RPC] } } };
const pub = createPublicClient({ chain, transport: http(RPC) });
const account = privateKeyToAccount(keys.label);
const wallet = createWalletClient({ account, chain, transport: http(RPC) });
const art = JSON.parse(readFileSync("out/Recouptide.sol/Recouptide.json", "utf8"));
const sdk = new ZamaSDK(createConfig({
  chains: [{ ...bscTestnet, network: RPC }], publicClient: pub, walletClient: wallet,
  storage: memoryStorage, relayers: { [bscTestnet.id]: node() }, telemetry: "off",
}));

const out = { network: "anvil fork of bsc testnet", txGasCap: TX_GAS_CAP.toString(), started: new Date().toISOString(), runs: [] };
try {
  await pub.request({ method: "anvil_setBalance", params: [account.address, "0x8AC7230489E80000"] });
  const dh = await wallet.deployContract({ abi: art.abi, bytecode: art.bytecode.object, args: [CUSDC] });
  const W = (await pub.waitForTransactionReceipt({ hash: dh })).contractAddress;
  out.ledger = W;
  for (const n of SIZES) {
    const payees = Array.from({ length: n }, (_, i) => privateKeyToAccount(`0x${(i + 1).toString(16).padStart(64, "0")}`).address);
    const splits = payees.map((_, i) => BigInt(i === n - 1 ? 10_000 - Math.floor(10_000 / n) * (n - 1) : Math.floor(10_000 / n)));
    const enc = await sdk.encrypt({
      values: [...splits.map((v) => ({ value: v, type: "euint16" })), { value: 5000n, type: "euint64" }],
      contractAddress: W, userAddress: account.address,
    });
    const ev = enc.encryptedValues;
    const hash = await wallet.writeContract({
      address: W, abi: art.abi, functionName: "register",
      args: [payees[0], payees, ev.slice(0, n), ev[n], enc.inputProof], gas: TX_GAS_CAP, // payee 0 is the artist
    });
    const r = await pub.waitForTransactionReceipt({ hash });
    out.runs.push({ payees: n, status: r.status, gasUsed: r.gasUsed.toString(), shareOfCap: Number(r.gasUsed * 1000n / TX_GAS_CAP) / 10 });
    console.log(`register ${n} payees: ${r.status} gas=${r.gasUsed} (${Number(r.gasUsed * 1000n / TX_GAS_CAP) / 10}% of the cap)`);
  }
} catch (e) {
  out.error = String(e.stack ?? e).slice(0, 2000);
  console.error(e);
  process.exitCode = 1;
} finally {
  mkdirSync("deploy", { recursive: true });
  writeFileSync("deploy/fork-register-gas.json", JSON.stringify(out, null, 2));
  sdk.terminate?.();
  setTimeout(() => process.exit(process.exitCode ?? 0), 500);
}
