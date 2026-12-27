// Recouptide page. Payees read their own figures with one signed permit; the label registers a
// catalogue, funds the advance, submits the split check, changes the split table or cancels a pending
// check, withdraws recouped money and closes; a distributor pays royalties in; anyone can settle a
// payee's total across table changes. Every amount and split is encrypted in the browser before it is sent.
const K = globalThis.RecouptideKit;
const $ = (id) => document.getElementById(id);
const CHAIN_HEX = "0x61"; // 97
const RPC = "https://bsc-testnet.bnbchain.org";
const CUSDC = "0xbD875FBC6048461f703691793049Da082CeF9e78"; // cUSDCMock, Zama registry
const USDC = "0xF468c93b4F9c5Fc72698d0674B7C5c61ceD124DC"; // its underlying test USDC (open mint)

const b32 = { type: "bytes32" };
const ABI = [
  { type: "function", name: "catalogue", stateMutability: "view", inputs: [{ type: "uint256" }],
    outputs: [{ type: "address", name: "label" }, { type: "address", name: "artist" }, { type: "uint8", name: "status" },
      { type: "bool", name: "funded" }, { type: "uint32", name: "version" }, { type: "uint64", name: "payments" }, { type: "address[]", name: "payees" }] },
  { type: "function", name: "catalogueCount", stateMutability: "view", inputs: [], outputs: [{ type: "uint256" }] },
  { type: "function", name: "checkInfo", stateMutability: "view", inputs: [{ type: "uint256" }], outputs: [{ type: "uint64", name: "checkStarted" }, { type: "uint32", name: "lastActive" }] },
  { type: "function", name: "payeeHandles", stateMutability: "view", inputs: [{ type: "uint256" }, { type: "address" }],
    outputs: [{ ...b32, name: "split" }, { ...b32, name: "entitled" }, { ...b32, name: "credited" }, { ...b32, name: "lastClaim" }] },
  { type: "function", name: "dealHandles", stateMutability: "view", inputs: [{ type: "uint256" }],
    outputs: [{ type: "tuple", name: "h", components: ["rate", "advance", "remaining", "recouped", "labelPaid", "grossIn", "pendingNet", "dust"].map((n) => ({ ...b32, name: n })) }] },
  { type: "function", name: "validityHandle", stateMutability: "view", inputs: [{ type: "uint256" }], outputs: [b32] },
  { type: "function", name: "cursor", stateMutability: "view", inputs: [{ type: "uint256" }, { type: "address" }], outputs: [{ type: "uint32", name: "seen" }, { type: "uint32", name: "version" }] },
  { type: "function", name: "updateSplits", stateMutability: "nonpayable", inputs: [{ type: "uint256" }, { type: "address[]" }, { type: "bytes32[]" }, { type: "bytes" }], outputs: [] },
  { type: "function", name: "cancelCheck", stateMutability: "nonpayable", inputs: [{ type: "uint256" }], outputs: [] },
  { type: "function", name: "settle", stateMutability: "nonpayable", inputs: [{ type: "uint256" }, { type: "address" }, { type: "uint32" }], outputs: [] },
  { type: "function", name: "register", stateMutability: "nonpayable", inputs: [{ type: "address" }, { type: "address[]" }, { type: "bytes32[]" }, b32, { type: "bytes" }], outputs: [{ type: "uint256" }] },
  { type: "function", name: "confirmCheck", stateMutability: "nonpayable", inputs: [{ type: "uint256" }, { type: "bool" }, { type: "bytes" }], outputs: [] },
  { type: "function", name: "fundAdvance", stateMutability: "nonpayable", inputs: [{ type: "uint256" }, b32, { type: "bytes" }], outputs: [] },
  { type: "function", name: "pay", stateMutability: "nonpayable", inputs: [{ type: "uint256" }, b32, { type: "bytes" }], outputs: [] },
  ...["refresh", "claim", "claimRecouped", "close"].map((name) => ({ type: "function", name, stateMutability: "nonpayable", inputs: [{ type: "uint256" }], outputs: [] })),
];
const TOKEN = [
  { type: "function", name: "mint", stateMutability: "nonpayable", inputs: [{ type: "address" }, { type: "uint256" }], outputs: [] },
  { type: "function", name: "approve", stateMutability: "nonpayable", inputs: [{ type: "address" }, { type: "uint256" }], outputs: [{ type: "bool" }] },
  { type: "function", name: "wrap", stateMutability: "nonpayable", inputs: [{ type: "address" }, { type: "uint256" }], outputs: [] },
  { type: "function", name: "setOperator", stateMutability: "nonpayable", inputs: [{ type: "address" }, { type: "uint48" }], outputs: [] },
];
const STATUS = ["not registered", "waiting for its split check", "active", "split check failed", "closed"];
const ZERO = "0x" + "0".repeat(64);
const REGISTERED = "0x51d3b3e4bebfd3b45b9bc059424e3585b3357cac290991e2c96aa1952a8090f7"; // Registered(uint256,address,address,uint256)

let st = {};

function say(msg, bad = false) {
  $("status").textContent = msg;
  $("status").className = bad ? "bad" : "";
}
const money = (v) => (Number(v) / 1e6).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 6 }) + " cUSDC";
const pct = (v) => (Number(v) / 100).toLocaleString("en-US", { maximumFractionDigits: 2 }) + "%";
const short = (a) => a.slice(0, 6) + "..." + a.slice(-4);
const same = (a, b) => a.toLowerCase() === b.toLowerCase();

/** "12.5" -> 12500000n (6 decimals); refuses anything that is not a plain positive number */
function baseUnits(text) {
  const m = /^\s*(\d+)(?:\.(\d{0,6}))?\s*$/.exec(text);
  if (!m) throw new Error(`"${text}" is not an amount`);
  return BigInt(m[1]) * 1_000_000n + BigInt((m[2] ?? "").padEnd(6, "0"));
}
/** "33.33" -> 3333n basis points */
function bps(text) {
  const m = /^\s*(\d{1,3})(?:\.(\d{0,2}))?\s*$/.exec(text);
  if (!m) throw new Error(`"${text}" is not a percentage`);
  return BigInt(m[1]) * 100n + BigInt((m[2] ?? "").padEnd(2, "0"));
}

function resetFigures() {
  for (const id of ["split", "owed", "paid", "waiting", "rate", "advance", "remaining", "recouped", "gross"]) $(id).textContent = "hidden";
}

async function connect() {
  try {
    if (!window.ethereum) return say("No wallet found in this browser. Install one that supports BNB Smart Chain testnet.", true);
    const ledger = $("ledger").value.trim();
    if (!/^0x[0-9a-fA-F]{40}$/.test(ledger)) return say("Enter the ledger contract address (0x followed by 40 hex characters).", true);
    const [account] = await window.ethereum.request({ method: "eth_requestAccounts" });
    const chainId = await window.ethereum.request({ method: "eth_chainId" });
    if (chainId !== CHAIN_HEX) {
      try {
        await window.ethereum.request({ method: "wallet_switchEthereumChain", params: [{ chainId: CHAIN_HEX }] });
      } catch {
        return say("Switch your wallet to BNB Smart Chain testnet (chain 97), then connect again.", true);
      }
    }
    const pub = K.createPublicClient({ chain: K.viemBscTestnet, transport: K.http(RPC) });
    const wallet = K.createWalletClient({ account, chain: K.viemBscTestnet, transport: K.custom(window.ethereum) });
    const sdk = new K.ZamaSDK(K.createConfig({
      chains: [K.bscTestnet], publicClient: pub, walletClient: wallet, storage: K.memoryStorage,
      relayers: { [K.bscTestnet.id]: K.web() }, telemetry: "off",
    }));
    st = { ledger, account, pub, wallet, sdk };
    for (const id of ["dollars", "pay", "newcat", "settlesec"]) $(id).hidden = false;
    await load();
  } catch (e) {
    say("Could not connect: " + (e.shortMessage || e.message), true);
  }
}

/** read the chosen catalogue and show the panels this account may use */
async function load() {
  const { pub, ledger, account } = st;
  const id = BigInt($("cat").value.trim() || "1");
  st.id = id;
  resetFigures();
  $("acct").textContent = short(account);
  const [label, artist, status, , , payments, payees] = await pub.readContract({ address: ledger, abi: ABI, functionName: "catalogue", args: [id] });
  st.label = label;
  st.payees = payees;
  const [seen, version] = await pub.readContract({ address: ledger, abi: ABI, functionName: "cursor", args: [id, account] });
  $("tableInfo").textContent = `Split table version ${version}; ${payees.length} payees.`;
  $("cursorInfo").textContent = payees.some((p) => same(p, account)) ? `Your total is folded up to table ${seen} of ${version}.` : `Current split table: version ${version}.`;
  if (!$("newTable").value && payees.length) $("newTable").value = payees.map((p) => `${p}, `).join("\n");
  const isPayee = payees.some((p) => same(p, account));
  const isLabel = same(label, account);
  const isArtist = same(artist, account);
  $("mine").hidden = !isPayee;
  $("deal").hidden = !(isLabel || isArtist);
  $("manage").hidden = !isLabel;
  for (const x of ["recoupedLabel", "recouped"]) $(x).hidden = !(isLabel || isArtist);
  for (const x of ["grossLabel", "gross"]) $(x).hidden = !isLabel;
  $("reveal").hidden = !(isPayee || isLabel || isArtist);
  if (status === 0) return say(`Catalogue ${id} does not exist yet. A label can register one below.`);
  let who = isPayee ? "a payee" : "not a payee";
  if (isLabel) who += ", and the label";
  if (isArtist) who += ", and the artist";
  say(`Catalogue ${id} is ${STATUS[status] ?? "unknown"}; ${payments} payments so far. This account is ${who}.`);
}

async function decryptMine() {
  const { sdk, pub, ledger, id, account, label } = st;
  const out = {};
  const want = [];
  const [split, entitled, credited] = await pub.readContract({ address: ledger, abi: ABI, functionName: "payeeHandles", args: [id, account] });
  if (!$("mine").hidden) want.push(["split", split], ["owed", entitled], ["paid", credited]);
  if (!$("deal").hidden) {
    const h = await pub.readContract({ address: ledger, abi: ABI, functionName: "dealHandles", args: [id] });
    want.push(["rate", h.rate], ["advance", h.advance], ["remaining", h.remaining], ["recouped", h.recouped]);
    if (same(label, account)) want.push(["gross", h.grossIn]);
  }
  // a value the ledger never wrote (no payout yet, say) has no handle: it is zero, nothing to decrypt
  for (const [k, h] of want) if (h === ZERO) out[k] = 0n;
  const live = want.filter(([, h]) => h !== ZERO);
  if (live.length) {
    const clear = await sdk.decryption.decryptValues(live.map(([, h]) => ({ encryptedValue: h, contractAddress: ledger })));
    for (const [k, h] of live) out[k] = BigInt(clear[h]);
  }
  return out;
}

async function reveal() {
  try {
    say("Asking your wallet for the read permission...");
    const v = await decryptMine();
    if ("split" in v) $("split").textContent = pct(v.split);
    if ("owed" in v) $("owed").textContent = money(v.owed);
    if ("paid" in v) $("paid").textContent = money(v.paid);
    if ("owed" in v && "paid" in v) $("waiting").textContent = money(v.owed - v.paid);
    if ("rate" in v) $("rate").textContent = pct(v.rate);
    if ("advance" in v) $("advance").textContent = money(v.advance);
    if ("remaining" in v) $("remaining").textContent = money(v.remaining);
    if ("recouped" in v) $("recouped").textContent = money(v.recouped);
    if ("gross" in v) $("gross").textContent = money(v.gross);
    say("Figures decrypted for this account only.");
  } catch (e) {
    say("Could not decrypt: " + (e.shortMessage || e.message) + ". A value from a transaction mined in the last minute may not be readable yet; try again shortly.", true);
  }
}

/** send one transaction, wait for it, report; returns the receipt or undefined */
async function tx(what, req) {
  say(`${what}: confirm in your wallet.`);
  const hash = await st.wallet.writeContract({ ...req, account: st.account, chain: K.viemBscTestnet });
  say(`${what}: waiting for ${hash}`);
  const r = await st.pub.waitForTransactionReceipt({ hash });
  if (r.status !== "success") throw new Error(`${what} reverted (${hash})`);
  say(`${what}: done (${hash}).`);
  return r;
}

function guarded(fn) {
  return async () => {
    try {
      await fn();
    } catch (e) {
      say((e.shortMessage || e.message).slice(0, 300), true);
    }
  };
}

async function encryptFor(values) {
  say("Encrypting in this browser...");
  return st.sdk.encrypt({ values, contractAddress: st.ledger, userAddress: st.account });
}

const send = (fn) => guarded(async () => {
  await tx(fn, { address: st.ledger, abi: ABI, functionName: fn, args: [st.id] });
  await load().catch(() => {});
  if (fn === "refresh" || fn === "claim") say(`${fn} done. Press "Show my figures" in a minute to read the new amounts.`);
  if (fn === "claimRecouped") say("claimRecouped: done. Your cUSDC balance holds the recouped money.");
  if (fn === "cancelCheck") say("cancelCheck: done. The last valid split table is back in effect.");
});

const getDollars = guarded(async () => {
  const amount = baseUnits($("mintAmt").value);
  await tx("Mint test USDC", { address: USDC, abi: TOKEN, functionName: "mint", args: [st.account, amount] });
  await tx("Approve the wrapper", { address: USDC, abi: TOKEN, functionName: "approve", args: [CUSDC, amount] });
  await tx("Wrap into cUSDCMock", { address: CUSDC, abi: TOKEN, functionName: "wrap", args: [st.account, amount] });
});

const allowLedger = guarded(async () => {
  const until = Math.floor(Date.now() / 1000) + 30 * 86400;
  await tx("Let the ledger move my cUSDC", { address: CUSDC, abi: TOKEN, functionName: "setOperator", args: [st.ledger, until] });
});

const payIn = guarded(async () => {
  const enc = await encryptFor([{ value: baseUnits($("payAmt").value), type: "euint64" }]);
  await tx("Pay royalties", { address: st.ledger, abi: ABI, functionName: "pay", args: [st.id, enc.encryptedValues[0], enc.inputProof] });
  await load();
  say("Pay royalties: done. A payment above your cUSDC balance moves nothing; the amount stays private either way.");
});

/** "address, percent" lines -> [[address, bps]]; at least three, each above zero, summing to 100% */
function parseTable(text) {
  const rows = text.split("\n").map((l) => l.trim()).filter(Boolean).map((l) => {
    const [addr, p] = l.split(",").map((x) => x.trim());
    if (!/^0x[0-9a-fA-F]{40}$/.test(addr ?? "")) throw new Error(`"${l}" does not start with an address`);
    return [addr, bps(p ?? "")];
  });
  if (rows.length < 3) throw new Error("A split table needs at least three payees.");
  if (rows.some(([, s]) => s === 0n)) throw new Error("Every split must be above zero.");
  const total = rows.reduce((a, [, s]) => a + s, 0n);
  if (total !== 10_000n) throw new Error(`The splits add up to ${Number(total) / 100}%, not 100%.`);
  return rows;
}

const updateTable = guarded(async () => {
  const rows = parseTable($("newTable").value);
  const byAddr = new Map(rows.map(([a, s]) => [a.toLowerCase(), [a, s]]));
  const missing = st.payees.filter((p) => !byAddr.has(p.toLowerCase()));
  if (missing.length) throw new Error(`Payees cannot be removed; give ${short(missing[0])} a split.`);
  // the contract expects existing payees first, in their order, then the new ones
  const ordered = [...st.payees.map((p) => byAddr.get(p.toLowerCase())), ...rows.filter(([a]) => !st.payees.some((p) => same(p, a)))];
  const added = ordered.slice(st.payees.length).map(([a]) => a);
  const enc = await encryptFor(ordered.map(([, s]) => ({ value: s, type: "euint16" })));
  await tx("Change the split table", { address: st.ledger, abi: ABI, functionName: "updateSplits", args: [st.id, added, enc.encryptedValues, enc.inputProof] });
  await load();
  say('Change the split table: done. Payments wait until "Submit the split check" confirms it.');
});

const settlePayee = guarded(async () => {
  const who = $("settleWho").value.trim();
  if (!/^0x[0-9a-fA-F]{40}$/.test(who)) throw new Error("Enter the payee's address.");
  await tx("Settle", { address: st.ledger, abi: ABI, functionName: "settle", args: [st.id, who, 8] });
  const [seen, version] = await st.pub.readContract({ address: st.ledger, abi: ABI, functionName: "cursor", args: [st.id, who] });
  await load();
  $("cursorInfo").textContent = `${short(who)}: folded up to table ${seen} of ${version}.`;
  say(`Settle: done. ${short(who)} is at table ${seen} of ${version}.`);
});

const registerCat = guarded(async () => {
  const artist = $("artistAddr").value.trim();
  if (!/^0x[0-9a-fA-F]{40}$/.test(artist)) throw new Error("Enter the artist's address.");
  const rows = parseTable($("payeeList").value);
  if (!rows.some(([a]) => same(a, artist))) throw new Error("The artist must be one of the payees.");
  const enc = await encryptFor([...rows.map(([, s]) => ({ value: s, type: "euint16" })), { value: bps($("rateIn").value), type: "euint64" }]);
  const ev = enc.encryptedValues;
  const r = await tx("Register catalogue", { address: st.ledger, abi: ABI, functionName: "register",
    args: [artist, rows.map(([a]) => a), ev.slice(0, rows.length), ev[rows.length], enc.inputProof] });
  // the id comes from this transaction's own event, not from a counter someone else may have moved
  const log = r.logs.find((l) => same(l.address, st.ledger) && l.topics[0] === REGISTERED);
  const n = BigInt(log.topics[1]);
  $("cat").value = String(n);
  await load();
  say(`Registered catalogue ${n}. Next: fund the advance (if there is one), then "Submit the split check" once its result is ready (about a minute).`);
});

const submitCheck = guarded(async () => {
  const h = await st.pub.readContract({ address: st.ledger, abi: ABI, functionName: "validityHandle", args: [st.id] });
  say("Fetching the signed check result from the Zama key service...");
  let r;
  try {
    r = await st.sdk.decryption.decryptPublicValues([h], { timeout: 60_000 });
  } catch (e) {
    throw new Error("The check result is not available yet (" + (e.shortMessage || e.message).slice(0, 120) + "). Try again in a minute.");
  }
  const valid = Boolean(r.clearValues[h]);
  await tx(valid ? "Confirm: splits add up to 100%" : "Record: splits do not add up", { address: st.ledger, abi: ABI, functionName: "confirmCheck", args: [st.id, valid, r.decryptionProof] });
  await load();
});

const fund = guarded(async () => {
  const enc = await encryptFor([{ value: baseUnits($("advAmt").value), type: "euint64" }]);
  await tx("Fund the advance", { address: st.ledger, abi: ABI, functionName: "fundAdvance", args: [st.id, enc.encryptedValues[0], enc.inputProof] });
  await load();
  say("Fund the advance: done. The artist received it in cUSDC.");
});

/** the read-only view of the deployment: public state only, no wallet */
async function loadPublic(d) {
  const ex = d.explorer ?? "https://testnet.bscscan.com";
  const link = (a, text) => { a.href = `${ex}/address/${text}`; a.textContent = text; };
  link($("ledgerLink"), d.ledger);
  if (d.token) link($("tokenLink"), d.token);
  const list = $("txList");
  for (const t of d.txs ?? []) {
    const li = document.createElement("li");
    const a = document.createElement("a");
    a.href = `${ex}/tx/${t.hash}`;
    a.textContent = `${t.what}`;
    li.append(a, ` (${t.from})`);
    list.append(li);
  }
  const pub = K.createPublicClient({ chain: K.viemBscTestnet, transport: K.http(RPC) });
  const n = Number(await pub.readContract({ address: d.ledger, abi: ABI, functionName: "catalogueCount" }));
  $("catCount").textContent = `${n}`;
  const notes = Object.fromEntries((d.catalogues ?? []).map((c) => [c.id, c.note]));
  for (let id = 1; id <= n; id++) {
    const [label, artist, status, funded, version, payments, payees] = await pub.readContract({ address: d.ledger, abi: ABI, functionName: "catalogue", args: [BigInt(id)] });
    const [, lastActive] = await pub.readContract({ address: d.ledger, abi: ABI, functionName: "checkInfo", args: [BigInt(id)] });
    const card = document.createElement("div");
    card.className = "card";
    card.dataset.catalogue = String(id);
    const h = document.createElement("h3");
    h.textContent = `Catalogue ${id}${notes[id] ? `: ${notes[id]}` : ""}`;
    const dl = document.createElement("dl");
    const row = (k, v, cls) => {
      const dt = document.createElement("dt");
      dt.textContent = k;
      const dd = document.createElement("dd");
      dd.textContent = v;
      if (cls) dd.className = cls;
      dl.append(dt, dd);
    };
    const state = ["not registered", "waiting for its split check", "open", "split check failed", "closed"][status] ?? "unknown";
    row("State", state, "state");
    row("Payees", `${payees.length}: ${payees.map(short).join(", ")}`);
    row("Artist / label", `${short(artist)} / ${short(label)}`);
    row("Split table", `version ${version}; ${lastActive > 0 ? `version ${lastActive} passed its check` : "no table has passed yet"}`);
    row("Payments", `${payments}`, "payments");
    row("Advance funded", funded ? "yes (amount encrypted)" : "no");
    row("Amounts and shares", "encrypted: see who can read each, below");
    card.append(h, dl);
    $("catCards").append(card);
  }
}

async function init() {
  let d = {};
  try {
    d = await (await fetch("deployment.json", { cache: "no-store" })).json();
    if (d.ledger) $("ledger").value = d.ledger;
  } catch {
    /* no deployment file: the address is typed in */
  }
  if (d.ledger) loadPublic(d).catch((e) => { $("catCount").textContent = "could not read the chain: " + (e.shortMessage || e.message); });
  else $("live").hidden = true;
  $("connect").addEventListener("click", connect);
  $("cat").addEventListener("change", () => st.pub && load().catch((e) => say(e.message, true)));
  $("reveal").addEventListener("click", reveal);
  $("refresh").addEventListener("click", send("refresh"));
  $("claim").addEventListener("click", send("claim"));
  $("mint").addEventListener("click", getDollars);
  $("operator").addEventListener("click", allowLedger);
  $("payBtn").addEventListener("click", payIn);
  $("registerBtn").addEventListener("click", registerCat);
  $("checkBtn").addEventListener("click", submitCheck);
  $("fundBtn").addEventListener("click", fund);
  $("recoupBtn").addEventListener("click", send("claimRecouped"));
  $("closeBtn").addEventListener("click", send("close"));
  $("updateBtn").addEventListener("click", updateTable);
  $("cancelBtn").addEventListener("click", send("cancelCheck"));
  $("settleBtn").addEventListener("click", settlePayee);
  if (window.ethereum?.on) window.ethereum.on("accountsChanged", () => { resetFigures(); for (const x of ["mine", "deal", "manage"]) $(x).hidden = true; say("Account changed: connect again."); });
}
init();
