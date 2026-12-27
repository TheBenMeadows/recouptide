// The page's read paths against the live BSC testnet deployment, headlessly, for each role: connect
// with a test wallet that holds that role's testnet key, sign the one decryption permit, let the
// Zama KMS decrypt, and compare what the page shows with the figures `e2e/run.mjs` checked. Saves a
// full-page screenshot per role at 2x into evidence/, and each visible panel on its own.
//   node web/tools/live.test.mjs        (reads web/deployment.json and deploy/bsc-testnet.json)
import { createServer } from "node:http";
import { readFileSync, existsSync, mkdirSync } from "node:fs";
import { join, extname } from "node:path";
import { chromium } from "playwright-core";
import { privateKeyToAccount } from "viem/accounts";

const ROOT = new URL("..", import.meta.url).pathname;
const REPO = new URL("../..", import.meta.url).pathname;
const RPC = "https://bsc-testnet.bnbchain.org";
const dep = JSON.parse(readFileSync(join(ROOT, "deployment.json"), "utf8"));
const run = JSON.parse(readFileSync(join(REPO, "deploy/bsc-testnet.json"), "utf8"));
const keys = JSON.parse(readFileSync(process.env.KEYS ?? join(REPO, "../keys/keys.json"), "utf8"));
if (!dep.ledger) throw new Error("web/deployment.json has no ledger address");

const TYPES = { ".html": "text/html", ".js": "text/javascript", ".json": "application/json" };
const server = createServer((req, res) => {
  const path = join(ROOT, decodeURIComponent(req.url.split("?")[0]).replace(/^\/$/, "/index.html"));
  if (!path.startsWith(ROOT) || !existsSync(path)) return res.writeHead(404).end();
  res.writeHead(200, { "content-type": TYPES[extname(path)] ?? "application/octet-stream" }).end(readFileSync(path));
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const URL0 = `http://127.0.0.1:${server.address().port}/`;
mkdirSync(join(REPO, "evidence"), { recursive: true });

const results = [];
const check = (what, ok, detail = "") => {
  results.push({ what, ok });
  console.log(`${ok ? "pass" : "FAIL"} ${what}${detail ? " - " + String(detail).slice(0, 160) : ""}`);
};
const money = (v) => (Number(v) / 1e6).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 6 }) + " cUSDC";
const pct = (v) => (Number(v) / 100).toLocaleString("en-US", { maximumFractionDigits: 2 }) + "%";

const want = run.expected;
const splitsB = { artist: 5000n, producer: 2000n, writer: 3000n };
const browser = await chromium.launch();
async function role(name, key, expect, catalogue = 1) {
  const ctx = await browser.newContext({ viewport: { width: 430, height: 932 }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  page.on("pageerror", (e) => console.log("pageerror", e.message));
  if (key) {
    const acct = privateKeyToAccount(key);
    await page.exposeFunction("__wallet", async (method, params) => {
      if (method === "eth_requestAccounts" || method === "eth_accounts") return [acct.address];
      if (method === "eth_chainId") return "0x61";
      if (method === "eth_signTypedData_v4") {
        const td = JSON.parse(params[1]);
        delete td.types.EIP712Domain;
        return acct.signTypedData(td);
      }
      if (method === "eth_sendTransaction") throw new Error("the live read test sends no transactions");
      const r = await fetch(RPC, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
      const j = await r.json();
      if (j.error) throw new Error(j.error.message);
      return j.result;
    });
    await page.addInitScript(() => {
      window.ethereum = { request: ({ method, params }) => window.__wallet(method, params ?? []), on() {} };
    });
  }
  await page.goto(URL0);
  await page.waitForFunction(() => document.getElementById("ledger").value.length === 42, null, { timeout: 15000 }).catch(() => {});
  if (key) {
    await page.fill("#cat", String(catalogue));
    await page.click("#connect");
    await page.waitForFunction((k) => new RegExp(`Catalogue ${k}`).test(document.getElementById("status").textContent), catalogue, { timeout: 60000 }).catch(() => {});
    if (expect) {
      await page.click("#reveal");
      await page.waitForFunction(() => /decrypted for this account only|Could not decrypt/.test(document.getElementById("status").textContent), null, { timeout: 180000 }).catch(() => {});
      const status = await page.textContent("#status");
      check(`${name}: the page decrypted this account's figures`, /decrypted for this account only/.test(status), status);
      for (const [id, text] of Object.entries(expect)) {
        const shown = (await page.textContent(`#${id}`)).trim();
        check(`${name}: ${id} shows ${text}`, shown === text, shown);
      }
    }
  }
  const hidden = await page.evaluate(() => ["mine", "deal", "manage"].filter((x) => !document.getElementById(x).hidden));
  await page.screenshot({ path: join(REPO, "evidence", `${name}.png`), fullPage: true });
  // the panels a video needs, each on its own: the status line with the catalogue, and any private panel
  await page.locator("section", { has: page.locator("#connect") }).screenshot({ path: join(REPO, "evidence", `${name}-catalogue.png`) });
  for (const id of ["mine", "deal"]) {
    if (hidden.includes(id)) await page.locator(`#${id}`).screenshot({ path: join(REPO, "evidence", `${name}-${id}.png`) });
  }
  await ctx.close();
  return hidden;
}

/** the no-wallet view against what the chain says */
async function publicView() {
  const { createPublicClient, http } = await import("viem");
  const { bscTestnet } = await import("viem/chains");
  const art = JSON.parse(readFileSync(join(REPO, "out/Recouptide.sol/Recouptide.json"), "utf8"));
  const c = createPublicClient({ chain: bscTestnet, transport: http(RPC) });
  const n = Number(await c.readContract({ address: dep.ledger, abi: art.abi, functionName: "catalogueCount" }));
  const ctx = await browser.newContext({ viewport: { width: 430, height: 932 }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  await page.goto(URL0);
  await page.waitForFunction((k) => document.querySelectorAll("#catCards .card").length === k, n, { timeout: 60000 }).catch(() => {});
  check("public view: no wallet needed, catalogue count read from the chain", (await page.textContent("#catCount")).trim() === String(n), await page.textContent("#catCount"));
  for (let id = 1; id <= n; id++) {
    const [, , status, , , payments] = await c.readContract({ address: dep.ledger, abi: art.abi, functionName: "catalogue", args: [BigInt(id)] });
    const state = await page.textContent(`.card[data-catalogue="${id}"] .state`);
    const pays = await page.textContent(`.card[data-catalogue="${id}"] .payments`);
    const want = ["not registered", "waiting for its split check", "open", "split check failed", "closed"][status];
    check(`public view: catalogue ${id} shows "${want}" and ${payments} payments, as on chain`, state === want && pays === String(payments), `${state}, ${pays}`);
  }
  const txs = await page.locator("#txList li").count();
  check("public view: lists every transaction of the run with an explorer link", txs === dep.txs.length, `${txs} of ${dep.txs.length}`);
  await page.locator("#live").screenshot({ path: join(REPO, "evidence", "public-live.png") });
  const [sealed, txlist] = await page.locator("#live details").all();
  await sealed.evaluate((d) => (d.open = true));
  await sealed.screenshot({ path: join(REPO, "evidence", "public-encrypted.png") });
  await sealed.evaluate((d) => (d.open = false));
  await txlist.evaluate((d) => (d.open = true));
  await txlist.screenshot({ path: join(REPO, "evidence", "public-transactions.png") });
  await txlist.evaluate((d) => (d.open = false));
  await page.locator("#walk").screenshot({ path: join(REPO, "evidence", "public-walkthrough.png") });
  await page.screenshot({ path: join(REPO, "evidence", "public-full.png"), fullPage: true });
  await ctx.close();
}

try {
  const lab = await role("label", keys.label, {
    rate: pct(10_000n), advance: money(1000_000000n), remaining: money(BigInt(want.remaining)),
    recouped: money(BigInt(want.recouped)), gross: money(BigInt(want.gross)),
  });
  check("label: sees the deal and management panels, no payee panel", lab.includes("deal") && lab.includes("manage") && !lab.includes("mine"), lab.join(","));
  const art = await role("artist", keys.artist, {
    split: pct(splitsB.artist), owed: money(BigInt(want.payees.artist)), paid: money(BigInt(want.payees.artist)),
    rate: pct(10_000n), advance: money(1000_000000n), remaining: money(BigInt(want.remaining)), recouped: money(BigInt(want.recouped)),
  });
  check("artist: sees its own panel and the deal", art.includes("mine") && art.includes("deal") && !art.includes("manage"), art.join(","));
  const pro = await role("producer", keys.producer, {
    split: pct(splitsB.producer), owed: money(BigInt(want.payees.producer)), paid: money(BigInt(want.payees.producer)),
  });
  check("producer: sees only its own panel", pro.length === 1 && pro[0] === "mine", pro.join(","));
  const w2 = run.expected2;
  const wr = await role("writer-open", keys.writer, {
    split: pct(2500n), owed: money(BigInt(w2.payees.writer)), paid: money(0n), waiting: money(BigInt(w2.payees.writer)),
  }, 2);
  check("writer, open catalogue 2: sees only its own panel, with its share still waiting", wr.length === 1 && wr[0] === "mine", wr.join(","));
  const pub = await role("public", null, null);
  check("public: sees no private panel", pub.length === 0, pub.join(","));
  await publicView();
} finally {
  await browser.close();
  server.close();
}
const failed = results.filter((r) => !r.ok).length;
console.log(`${results.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
