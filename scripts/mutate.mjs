// Plant each bug from mutations/mutations.txt into src/Recouptide.sol, one at a time, run the test
// suite, and record whether the tests caught it. The source file is restored after every run.
// Usage: node scripts/mutate.mjs [name ...]   (no names = all)
import { readFileSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

const SRC = "src/Recouptide.sol";
const original = readFileSync(SRC, "utf8");
const only = new Set(process.argv.slice(2));

const blocks = [];
for (const chunk of readFileSync("mutations/mutations.txt", "utf8").split(/^## /m).slice(1)) {
  const lines = chunk.split("\n");
  const [name, ...why] = lines[0].split(":");
  const find = lines.find((l) => l.startsWith("FIND:"))?.slice(5);
  const replace = lines.find((l) => l.startsWith("REPLACE:"))?.slice(8) ?? "";
  if (find === undefined) throw new Error(`block ${name} has no FIND line`);
  blocks.push({ name: name.trim(), why: why.join(":").trim(), find, replace });
}

const rows = [];
try {
  for (const b of blocks) {
    if (only.size && !only.has(b.name)) continue;
    const count = original.split(b.find).length - 1;
    if (count !== 1) {
      rows.push([b.name, "FIND matched " + count + " times", "-"]);
      continue;
    }
    writeFileSync(SRC, original.replace(b.find, b.replace));
    const run = spawnSync("forge", ["test"], { encoding: "utf8", maxBuffer: 64 << 20 });
    const out = run.stdout + run.stderr;
    const failing = [...out.matchAll(/^\[FAIL[^\]]*\] (\S+)/gm)].map((m) => m[1]);
    const compiled = !/Compiler run failed/.test(out);
    const caught = compiled && run.status !== 0 && failing.length > 0;
    const verdict = !compiled ? "did not compile" : caught ? "caught" : "SURVIVED";
    rows.push([b.name, verdict, [...new Set(failing)].slice(0, 4).join(", ") + (failing.length > 4 ? ` (+${failing.length - 4})` : "")]);
    console.log(`${b.name}: ${verdict} (${failing.length} failing)`);
  }
} finally {
  writeFileSync(SRC, original);
}

const table = ["mutation\tresult\tfirst failing tests", ...rows.map((r) => r.join("\t"))].join("\n") + "\n";
writeFileSync("mutations/results.tsv", table);
console.log(table);
process.exit(rows.every((r) => r[1] === "caught") ? 0 : 1);
