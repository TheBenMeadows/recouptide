# Screenshots

Taken by `web/tools/live.test.mjs` on 2026-12-27 against the live BSC testnet deployment, ledger `0x433bfbf2d27859585adc3379025661615ff7574c` (record: `deploy/bsc-testnet.json`). Phone viewport 430 px wide at device scale 2. Each role's page was driven with that role's throwaway testnet key and decrypted its figures through the Zama testnet relayer; the test checked every figure shown against the run record before saving the picture (32 checks, all passed).

## No wallet

| File | Shows | Behind it |
|---|---|---|
| `public-live.png` | The read-only view the page opens on: ledger and token links, 2 catalogues, each with state, payees, split-table version and check result, payment count and "advance funded: yes (amount encrypted)" | `catalogueCount`, `catalogue(1)` (closed, version 2, 2 payments) and `catalogue(2)` (open, version 9, 9 payments), read from the chain |
| `public-encrypted.png` | The list of what stays encrypted and the only roles that can read each figure | ACL grants in the contract, checked in `test/Access.t.sol` |
| `public-transactions.png` | All 56 transactions of the run, each linked to BscScan | `web/deployment.json` |
| `public-walkthrough.png` | "What each party sees", built from the role pictures below | the role pictures below |
| `public-full.png`, `public.png` | The whole page with no wallet: with the encrypted list and the transactions closed, and as loaded by the per-role pass with no key | |
| `public-catalogue.png` | The connect panel before any wallet | |

## With each role's wallet

| File | Shows | Behind it |
|---|---|---|
| `label.png`, `label-deal.png`, `label-catalogue.png` | Catalogue 1 as the label: rate 100%, advance 1,000, advance left 0, recouped 1,000, total paid in 3,500; the management panel | payments 1,500 and 2,000; `fundAdvance`; `claimRecouped`; `close` |
| `artist.png`, `artist-deal.png`, `artist-mine.png`, `artist-catalogue.png` | Catalogue 1 as the artist: split 50%, owed 750, paid 750, and the deal figures it shares with the label | the artist's `claim` in catalogue 1 |
| `producer.png`, `producer-mine.png`, `producer-catalogue.png` | Catalogue 1 as the producer: split 20%, owed 850, paid 850, and no deal panel | the producer's `claim` in catalogue 1 |
| `writer-open.png`, `writer-open-mine.png`, `writer-open-catalogue.png` | Open catalogue 2 as the writer: split 25%, owed 345, paid 0, 345 waiting to be claimed | the writer's `refresh` in catalogue 2, with no claim |
