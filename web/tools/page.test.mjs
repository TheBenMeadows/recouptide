// Headless checks of the page in Chromium (playwright-core).
//   node web/tools/page.test.mjs                 layout, integrity, no-wallet path
//   FORK_RPC=http://127.0.0.1:18545 node web/tools/page.test.mjs
//        also drives the label, payer and payee flows with injected test wallets against a local
//        anvil fork of BSC testnet (real input proofs from the Zama testnet relayer)
// Not covered: a real wallet extension, its prompts, and anything that needs the Zama KMS (the
// split check result and decryption), which never sees a local fork.
// Chromium needs libnss3, libnspr4 and libasound2; without root, see web/tools/chromium-libs.sh.
// If Chromium cannot start, the test says so and exits 0 unless REQUIRE_BROWSER=1.
import { createServer } from "node:http";
import { readFileSync, existsSync } from "node:fs";
import { join, extname } from "node:path";
import { spawnSync } from "node:child_process";
import { chromium } from "playwright-core";

const ROOT = new URL("..", import.meta.url).pathname;
const REPO = new URL("../..", import.meta.url).pathname;
const TYPES = { ".html": "text/html", ".js": "text/javascript", ".json": "application/json" };
const server = createServer((req, res) => {
  const path = join(ROOT, decodeURIComponent(req.url.split("?")[0]).replace(/^\/$/, "/index.html"));
  if (!path.startsWith(ROOT) || !existsSync(path)) return res.writeHead(404).end();
  res.writeHead(200, { "content-type": TYPES[extname(path)] ?? "application/octet-stream" }).end(readFileSync(path));
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const URL0 = `http://127.0.0.1:${server.address().port}/`;

const results = [];
const check = (what, ok, detail = "") => {
  results.push({ what, ok, detail });
  console.log(`${ok ? "pass" : "FAIL"} ${what}${detail ? " - " + String(detail).slice(0, 160) : ""}`);
};

let browser;
try {
  browser = await chromium.launch({ executablePath: process.env.CHROME || undefined });
} catch (e) {
  console.log("SKIPPED: Chromium could not start (" + e.message.split("\n")[0] + ").");
  console.log("Install it with `node web/tools/node_modules/playwright-core/cli.js install chromium-headless-shell`;");
  console.log("without root, run web/tools/chromium-libs.sh and export the LD_LIBRARY_PATH it prints.");
  server.close();
  process.exit(process.env.REQUIRE_BROWSER ? 1 : 0);
}

async function statusText(page) {
  // a page that is busy encrypting may not answer at once
  for (let i = 0; i < 20; i++) {
    try {
      return await page.textContent("#status", { timeout: 15_000 });
    } catch {}
  }
  return "(the page did not answer for five minutes)";
}
/** wait until the status line matches `ok` (pass) or shows an error (fail) */
async function waitStatus(page, ok, timeout = 240_000) {
  const start = Date.now();
  while (Date.now() - start < timeout) {
    const t = await statusText(page);
    const bad = await page.evaluate(() => document.getElementById("status").className === "bad").catch(() => false);
    if (ok.test(t)) return { ok: true, text: t };
    if (bad) return { ok: false, text: t };
    await page.waitForTimeout(500);
  }
  return { ok: false, text: "timed out: " + (await statusText(page)) };
}

try {
  // 1. phone width, controls, motion, integrity
  for (const scheme of ["light", "dark"]) {
    const ctx = await browser.newContext({ viewport: { width: 375, height: 812 }, colorScheme: scheme });
    const page = await ctx.newPage();
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    await page.goto(URL0);
    await page.waitForFunction(() => globalThis.RecouptideKit !== undefined, null, { timeout: 30000 }).catch(() => {});
    // show every panel so all controls are measured
    await page.evaluate(() => document.querySelectorAll("section[hidden], [hidden]").forEach((e) => e.removeAttribute("hidden")));
    const m = await page.evaluate(() => ({
      kit: typeof globalThis.RecouptideKit,
      overflow: document.documentElement.scrollWidth - window.innerWidth,
      small: [...document.querySelectorAll("input,button,textarea")].filter((e) => parseFloat(getComputedStyle(e).fontSize) < 16).map((e) => e.id),
      controls: document.querySelectorAll("input,button,textarea").length,
      animations: document.getAnimations().length,
      bodyBg: getComputedStyle(document.body).backgroundColor,
    }));
    check(`[${scheme}] pinned SDK bundle loaded`, m.kit === "object");
    check(`[${scheme}] no horizontal scroll at 375 px, all panels open`, m.overflow <= 0, `overflow ${m.overflow}px`);
    check(`[${scheme}] all ${m.controls} inputs, text areas and buttons are 16 px or larger`, m.small.length === 0, m.small.join(","));
    check(`[${scheme}] no animations`, m.animations === 0);
    check(`[${scheme}] no page errors`, errors.length === 0, errors.join(" | "));
    if (scheme === "light") check("light background set", m.bodyBg === "rgb(247, 246, 242)", m.bodyBg);
    if (scheme === "dark") check("dark background set", m.bodyBg === "rgb(22, 22, 22)", m.bodyBg);
    await page.reload();
    await page.click("#connect");
    check(`[${scheme}] no wallet: says so`, /No wallet found/.test(await statusText(page)));
    await ctx.close();
  }

  // 2. a tampered bundle is refused by the integrity attribute
  {
    const ctx = await browser.newContext();
    const page = await ctx.newPage();
    await page.route("**/vendor/zama-sdk.js", (route) =>
      route.fulfill({ status: 200, contentType: "text/javascript", body: readFileSync(join(ROOT, "vendor/zama-sdk.js"), "utf8") + "\n//tampered" }));
    await page.goto(URL0);
    await page.waitForTimeout(1500);
    check("tampered SDK bundle is blocked", (await page.evaluate(() => typeof globalThis.RecouptideKit)) === "undefined");
    await ctx.close();
  }

  // 3. label, payer and payee flows against a local fork
  if (process.env.FORK_RPC) await forkFlows(process.env.FORK_RPC);
  else console.log("skip wallet flows: set FORK_RPC to a local anvil fork of BSC testnet");
} finally {
  await browser.close();
  server.close();
}

async function forkFlows(FORK) {
  const { createPublicClient, createWalletClient, http, keccak256, encodeAbiParameters, toHex, hexToBigInt } = await import("viem");
  const { privateKeyToAccount } = await import("viem/accounts");
  const { bscTestnet } = await import("viem/chains");
  const chain = { ...bscTestnet, rpcUrls: { default: { http: [FORK] } } };
  const pub = createPublicClient({ chain, transport: http(FORK) });
  const key = (i) => `0x${(0xa000 + i).toString(16).padStart(64, "0")}`; // fork-only test keys
  const [label, artist, producer, writer, payer] = [1, 2, 3, 4, 5].map((i) => privateKeyToAccount(key(i)));
  for (const a of [label, artist, producer, writer, payer]) await pub.request({ method: "anvil_setBalance", params: [a.address, "0x8AC7230489E80000"] });
  const art = JSON.parse(readFileSync(join(REPO, "out/Recouptide.sol/Recouptide.json"), "utf8"));
  const deployer = createWalletClient({ account: label, chain, transport: http(FORK) });
  const dh = await deployer.deployContract({ abi: art.abi, bytecode: art.bytecode.object, args: ["0xbD875FBC6048461f703691793049Da082CeF9e78"] });
  const ledger = (await pub.waitForTransactionReceipt({ hash: dh })).contractAddress;
  const cat = () => pub.readContract({ address: ledger, abi: art.abi, functionName: "catalogue", args: [1n] });

  async function as(acct) {
    const wallet = createWalletClient({ account: acct, chain, transport: http(FORK) });
    const ctx = await browser.newContext({ viewport: { width: 375, height: 812 } });
    const page = await ctx.newPage();
    page.on("pageerror", (e) => console.log("pageerror", e.message));
    await page.route("https://bsc-testnet.bnbchain.org/**", async (route) => {
      const r = await fetch(FORK, { method: "POST", headers: { "content-type": "application/json" }, body: route.request().postData() });
      route.fulfill({ status: r.status, contentType: "application/json", body: await r.text() });
    });
    // a test wallet: accounts and chain id answered here, transactions signed in node with the test key
    await page.exposeFunction("__wallet", async (method, params) => {
      if (method === "eth_requestAccounts" || method === "eth_accounts") return [acct.address];
      if (method === "eth_chainId") return "0x61";
      if (method === "eth_sendTransaction") {
        const t = params[0];
        return wallet.sendTransaction({ to: t.to, data: t.data, value: t.value ? hexToBigInt(t.value) : 0n, gas: t.gas ? hexToBigInt(t.gas) : undefined });
      }
      const r = await fetch(FORK, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
      const j = await r.json();
      if (j.error) throw new Error(j.error.message);
      return j.result;
    });
    await page.addInitScript(() => {
      window.ethereum = { request: ({ method, params }) => window.__wallet(method, params ?? []), on() {} };
    });
    await page.goto(URL0);
    await page.fill("#ledger", ledger);
    await page.fill("#cat", "1");
    await page.click("#connect");
    await waitStatus(page, /Catalogue 1/, 60_000);
    return { page, ctx };
  }
  const click = async (page, id, ok, what) => {
    await page.evaluate(() => { const e = document.getElementById("status"); e.textContent = ""; e.className = ""; });
    await page.click(id);
    const r = await waitStatus(page, ok);
    check(what, r.ok, r.text);
    return r.ok;
  };

  // label: test dollars, operator, register
  const L = await as(label);
  check("fork: a fresh ledger says the catalogue does not exist yet", /does not exist yet/.test(await statusText(L.page)));
  await L.page.fill("#mintAmt", "2000");
  await click(L.page, "#mint", /Wrap into cUSDCMock: done/, "fork: label gets test dollars (mint, approve, wrap)");
  await click(L.page, "#operator", /Let the ledger move my cUSDC: done/, "fork: label makes the ledger its operator");
  await L.page.fill("#artistAddr", artist.address);
  await L.page.fill("#payeeList", "0x1234, 50");
  await L.page.click("#registerBtn");
  check("fork: a malformed payee line is refused before anything is sent", /does not start with an address/.test(await statusText(L.page)));
  await L.page.fill("#payeeList", `${artist.address}, 50\n${producer.address}, 30\n${writer.address}, 30`);
  await L.page.click("#registerBtn");
  check("fork: splits that do not add up to 100% are refused in the page", /add up to 110%/.test(await statusText(L.page)));
  await L.page.fill("#payeeList", `${artist.address}, 70\n${producer.address}, 30\n${writer.address}, 0`);
  await L.page.click("#registerBtn");
  check("fork: a zero split is refused in the page", /above zero/.test(await statusText(L.page)));
  await L.page.fill("#payeeList", `${payer.address}, 50\n${producer.address}, 30\n${writer.address}, 20`);
  await L.page.click("#registerBtn");
  check("fork: a table without the artist is refused in the page", /artist must be one of the payees/.test(await statusText(L.page)));
  await L.page.fill("#payeeList", `${artist.address}, 50\n${producer.address}, 30\n${writer.address}, 20`);
  await click(L.page, "#registerBtn", /Registered catalogue 1/, "fork: label registers 3 encrypted splits and the rate from the page");
  check("fork: encryption ran in the SDK's worker, not on the page's main thread", L.page.workers().some((w) => /encrypt\.worker\.js/.test(w.url())), L.page.workers().map((w) => w.url()).join(" "));
  check("fork: on chain the catalogue waits for its split check", (await cat())[2] === 1);
  check("fork: the label sees its management panel", await L.page.evaluate(() => !document.getElementById("manage").hidden));
  await L.page.click("#checkBtn");
  const chk = await waitStatus(L.page, /Confirm|Record/, 90_000);
  check("fork: the split check reports clearly that no result is available (the KMS never sees a fork)", !chk.ok && /not available yet/.test(chk.text), chk.text);
  await click(L.page, "#fundBtn", /Fund the advance: done/, "fork: label funds the advance from the page");
  check("fork: on chain the advance is funded", (await cat())[3] === true);

  // test-only shortcut: mark the catalogue's first table as passed, because confirmCheck needs a
  // KMS signature that a fork cannot get (status Active, lastActive 1, _wasActive[1][1] true)
  const layout = JSON.parse(spawnSync("forge", ["inspect", "src/Recouptide.sol:Recouptide", "storageLayout", "--json", "--force"], { cwd: REPO, encoding: "utf8" }).stdout);
  const slotOf = (label) => BigInt(layout.storage.find((x) => x.label === label).slot);
  const struct = Object.values(layout.types).find((t) => t.label === "struct Recouptide.Catalogue");
  const member = (label) => struct.members.find((m) => m.label === label);
  const mapSlot = (key, slot) => hexToBigInt(keccak256(encodeAbiParameters([{ type: "uint256" }, { type: "uint256" }], [key, slot])));
  async function setField(base, m, value) {
    const slot = toHex(base + BigInt(m.slot), { size: 32 });
    const word = hexToBigInt(await pub.getStorageAt({ address: ledger, slot }));
    const shift = BigInt(m.offset) * 8n;
    const bytes = BigInt(layout.types[m.type].numberOfBytes) * 8n;
    const mask = ((1n << bytes) - 1n) << shift;
    await pub.request({ method: "anvil_setStorageAt", params: [ledger, slot, toHex((word & ~mask) | (value << shift), { size: 32 })] });
  }
  const catBase = mapSlot(1n, slotOf("_cat"));
  await setField(catBase, member("status"), 2n);
  await setField(catBase, member("lastActive"), 1n);
  const wasActive = mapSlot(1n, mapSlot(1n, slotOf("_wasActive")));
  await pub.request({ method: "anvil_setStorageAt", params: [ledger, toHex(wasActive, { size: 32 }), toHex(1n, { size: 32 })] });
  check("fork (test shortcut): first table marked as passed by storage writes", (await cat())[2] === 2);

  // payer: test dollars, operator, pay
  const P = await as(payer);
  check("fork: the payer sees no payee, deal or label panel", await P.page.evaluate(() => ["mine", "deal", "manage"].every((x) => document.getElementById(x).hidden)));
  await P.page.fill("#mintAmt", "1500");
  await click(P.page, "#mint", /Wrap into cUSDCMock: done/, "fork: payer gets test dollars");
  await click(P.page, "#operator", /done/, "fork: payer makes the ledger its operator");
  await P.page.fill("#payAmt", "1500");
  await click(P.page, "#payBtn", /Pay royalties: done/, "fork: payer pays 1,500 encrypted from the page");
  check("fork: on chain one payment is recorded", (await cat())[5] === 1n);

  // payee: panels and claim
  const A = await as(producer);
  check("fork: the producer sees its payee panel and not the deal", await A.page.evaluate(() => !document.getElementById("mine").hidden && document.getElementById("deal").hidden));
  check("fork: figures stay hidden until the reader asks", (await A.page.textContent("#split")) === "hidden");
  await click(A.page, "#claim", /claim done/, "fork: the producer claims from the page");

  // label: change the table, then cancel the pending check after a day
  await L.page.reload();
  await L.page.fill("#ledger", ledger);
  await L.page.fill("#cat", "1");
  await L.page.click("#connect");
  await waitStatus(L.page, /Catalogue 1/, 60_000);
  check("fork: the page shows the split table version", /version 1/.test(await L.page.textContent("#tableInfo")));
  await L.page.fill("#newTable", `${artist.address}, 50\n${producer.address}, 40`);
  await L.page.click("#updateBtn");
  check("fork: a new table that leaves a payee out is refused in the page", /at least three|cannot be removed/.test(await statusText(L.page)));
  await L.page.fill("#newTable", `${artist.address}, 40\n${producer.address}, 30\n${writer.address}, 20\n${payer.address}, 10`);
  await click(L.page, "#updateBtn", /Change the split table: done/, "fork: label changes the split table and adds a payee from the page (encrypted)");
  check("fork: on chain the new table waits for its check", (await cat())[2] === 1 && (await cat())[6].length === 4);
  await L.page.click("#cancelBtn");
  const early = await waitStatus(L.page, /cancelCheck: done/, 60_000);
  check("fork: cancelling before the timeout is refused", !early.ok, early.text);
  await pub.request({ method: "evm_increaseTime", params: [86_400] });
  await pub.request({ method: "evm_mine", params: [] });
  await click(L.page, "#cancelBtn", /cancelCheck: done/, "fork: after a day the label cancels the pending check from the page");
  check("fork: on chain the last valid table is back and the added payee is gone", (await cat())[2] === 2 && (await cat())[6].length === 3 && (await cat())[4] === 3);

  // anyone: settle a payee's total across the table changes
  await P.page.fill("#settleWho", producer.address);
  await click(P.page, "#settleBtn", /Settle: done/, "fork: the payer settles the producer's total from the page");
  const [pseen, pver] = await pub.readContract({ address: ledger, abi: art.abi, functionName: "cursor", args: [1n, producer.address] });
  check("fork: on chain the producer's total is folded up to the current table", pseen === pver, `${pseen}/${pver}`);

  // label: withdraw and close
  await L.page.fill("#cat", "1");
  await click(L.page, "#recoupBtn", /claimRecouped: done|Catalogue 1/, "fork: label withdraws recouped money");
  await click(L.page, "#closeBtn", /Catalogue 1 is closed/, "fork: label closes the catalogue");
  check("fork: on chain the catalogue is closed", (await cat())[2] === 4);
  for (const x of [L, P, A]) await x.ctx.close();
}

const failed = results.filter((r) => !r.ok).length;
console.log(`${results.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
