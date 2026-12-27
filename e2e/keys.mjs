// Create five throwaway testnet keys (label, artist, producer, writer, payer) in a file outside the
// repository, readable only by its owner. Prints the addresses, never the keys. Refuses to overwrite.
import { writeFileSync, existsSync, mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";

const file = process.env.KEYS ?? "../keys/keys.json";
if (existsSync(file)) {
  console.error(`${file} exists; not overwriting`);
  process.exit(1);
}
const keys = {};
for (const n of ["label", "artist", "producer", "writer", "payer"]) keys[n] = generatePrivateKey();
mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
writeFileSync(file, JSON.stringify(keys), { mode: 0o600 });
for (const [n, k] of Object.entries(keys)) console.log(n, privateKeyToAccount(k).address);
