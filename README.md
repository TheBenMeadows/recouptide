# Recouptide

[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/TheBenMeadows/recouptide/badge)](https://scorecard.dev/viewer/?uri=github.com/TheBenMeadows/recouptide)

**Royalty splits with an advance, kept on chain without publishing the deal:** every payment is split by encrypted shares, and the artist's share repays an encrypted advance before the artist is paid, on BNB Smart Chain testnet with Zama's FHE.

- **For** independent labels, publishers and distributors who pay several people from one income stream and front advances against it.
- **Why it must be encrypted:** the splits, the advance and how far the artist is from repaying it are the deal itself. A public ledger (0xSplits Recoup, for one) hands them to every rival label, to each collaborator about the others, and to any buyer pricing the catalogue, so no label would put a real deal on it.
- **Verify in two minutes:**
  1. Open the page, no wallet needed: https://thebenmeadows.github.io/recouptide/web/ (live catalogues, their public state, every transaction, and what each party sees).
  2. The contract on BscScan: [`0x433bfbf2d27859585adc3379025661615ff7574c`](https://testnet.bscscan.com/address/0x433bfbf2d27859585adc3379025661615ff7574c) (two catalogues: one closed worked example, one open with an unclaimed share).
  3. `forge test`: 78 tests pass; 44 planted bugs, every one caught by a test; `deploy/leak-check.txt`: no confidential figure appears anywhere on the public chain.

A label signs an artist, pays an advance, and agrees a recoupment rate and a split table: say the artist 50%, the producer 30% and the writer 20%. Every royalty payment is shared by the splits; the artist's share repays the advance at the agreed rate until it is cleared, while the producer and the writer are paid in full from the first payment. Recouptide runs that ledger on chain with the deal terms encrypted. Each payee decrypts its own split and payouts; the label and the artist decrypt the advance, the rate and what has been recouped; the public sees that a catalogue exists, when payments and claims happen, and one bit per split table: whether it is valid. What each party can work out beyond what it decrypts is stated in [the second table](#what-each-party-can-work-out), with tests.

## Who it is for

Independent labels, publishers and distributors who pay several people from one income stream and carry advances: record and publishing deals, film and book rights, creator funds that front money against future revenue.

## Why the data must be encrypted

These numbers are the deal. A public split table and a public advance tell every competing label what this artist signed for, tell each collaborator what the others got, and tell the market how far the artist is from recouping, which is the first thing a rival bidder or a catalogue buyer wants to know. That is why recoupment and split accounting live today in private statements that the payees cannot check.

Public on-chain versions exist (0xSplits Recoup; "The Advance" on Base Sepolia) and publish every one of those numbers. If Recouptide's state were public, it would break in exactly that way: the advance, the rate, each split and each payout would be readable by anyone. With FHE the contract still does the arithmetic (each payee's share, the recoupment out of the artist's share, the validity check) on ciphertexts, and the Zama key service releases each result only to the accounts the contract allowed.

## How it works

1. **Register.** The label sends three to 40 payee addresses, the artist among them (the artist may not be the label; the label may take a share as a payee), one encrypted split per payee in basis points, and the encrypted recoupment rate: the share of the artist's royalties that repays the advance. All under one input proof (`register`).
2. **Fund the advance.** The label pays the advance to the artist through the contract (`fundAdvance`), so the recorded advance is what the artist actually received (an ERC-7984 transfer the label cannot cover moves an encrypted zero, and the ledger records that zero). It can do this once, at any time before closing; payments by others cannot block it. Recoupment applies to the artist's earnings from that moment on.
3. **Check the table under encryption.** The contract checks that every split is above zero, that the splits add up to 10,000 in 32-bit arithmetic (a 16-bit sum could wrap around to 10,000), and that the rate is at most 10,000, and makes only that one combined `ebool` publicly decryptable. Anyone fetches the KMS-signed result and submits it (`confirmCheck`, verified with `FHE.checkSignatures`). A table that fails is rejected and payments stop.
4. **If the check never comes back.** After `CHECK_TIMEOUT` (one day) the label may `cancelCheck`, which brings back the last table that passed as a new version, or submit a new table. A failed table can be cancelled or replaced at once. Payees that a cancelled or failed table added are removed. A confirmation that lands first wins; a cancelled table can no longer be confirmed.
5. **Pay royalties.** A distributor pays in cUSDCMock (`pay`); the payment joins the pool. A payment costs the same whatever the number of payees.
6. **Claim.** Each payee pulls its share (`claim`). For the artist, of its earnings since funding, `min(earnings × rate / 10,000, advance)` is the label's and the rest is the artist's; the label pulls its part with `claimRecouped`. A claim costs the same whatever the number of payees.
7. **Change the table.** `updateSplits` replaces the split table (and can add payees). Payments stop until the new table passes its check; what payees earned under the old table stays theirs.
8. **Close.** `close` stops payments, splits any payment not yet split, and hands the rounding remainder to the label. Payees can still claim.

### Many table changes between two claims

Each table is a version, and a payee's earnings under finished versions are folded into its total at most 8 versions per call (`MAX_FOLD`), so no claim grows past the HCU or gas caps however often the label changes the table. After many changes a payee claims more than once, or anyone calls `settle(id, payee, n)` to advance that payee's cursor first; nothing is lost. Measured in `test/Versions.t.sol`: after 18, 19, 50 and 200 changes every call stayed within the caps and the payee collected its whole share (200 changes: 25 claims). Versions that never passed their check cost no FHE operation to skip (64 looked at per call). Funding the advance needs the artist's total to be up to date; if it is more than 8 tables behind, `settle` the artist first.

### Rounding: credits always equal inflow

The pool is turned into whole units: `units += pool / 10000`, and the remainder (under 10,000 base units, 0.01 cUSDC) stays in the pool and rides into the next payment. A payee with split `s` earns `s × units`, so the payees together earn exactly `10,000 × units`. The artist's earnings split exactly into its pay and the label's recoupment. So at every moment

    total paid in = Σ co-payees' earnings + artist's pay + recouped + remainder

exactly. When the label closes the catalogue the last remainder goes to the label. `test/Conservation.t.sol` checks this on 64 random catalogues, each funded before its first payment with one split table; table changes, cancels, late funding and batched settling are covered by the unit and version tests instead.

## Who can decrypt what

The contract's access grants, enforced by `test/Access.t.sol`: for every value below and every party, decryption succeeds exactly when the table says yes (22 values × 6 parties = 132 checks), and none of these values is publicly decryptable. A second test records every permission the ledger grants during a full scenario (the ACL's `Allowed` events, including handles no view returns) and checks each against this table; the only values the ledger makes public are the split-check bits.

| Value | Label | Artist (also a payee) | Producer | Writer | Payer | Anyone else |
|---|---|---|---|---|---|---|
| Recoupment rate | yes | yes | no | no | no | no |
| Advance | yes | yes | no | no | no | no |
| Advance still to recoup | yes | yes | no | no | no | no |
| Total recouped (from the artist's share) | yes | yes | no | no | no | no |
| Withdrawn by the label | yes | no | no | no | no | no |
| Total paid in | yes | no | no | no | no | no |
| Rounding remainder, and the remainder handed over at close | yes | no | no | no | no | no |
| Internal unit counter; artist's earnings when funded | no | no | no | no | no | no |
| A payee's split | no (it entered them) | own only | own only | own only | no | no |
| A payee's total owed, total paid out, last claim | no | own only | own only | own only | no | no |
| Whether a split table is valid (one bit per table) | public | public | public | public | public | public |

## What each payee can check

- **Producer, writer and any other co-payee:** nothing is deducted from their pay. Each earns exactly its split of every payment. It can decrypt its split and its totals; it cannot see the advance or the rate, and does not need to, because they do not touch its pay. It cannot verify that payments into the catalogue are complete (that is between the label and the payers).
- **Artist:** the only payee whose pay is reduced. It can decrypt the advance (and check it against the cUSDC it received), the rate, what has been recouped and what is left, and its own earnings, so it can recompute the deduction itself.
- **Everyone:** the public bit says the table is valid: every split above zero, all adding up to 100%, rate at most 100%.

## What each party can work out

Decryption rights are not the whole story. From what it may decrypt, plus public data, each party can derive more. `test/Inference.t.sol` derives each item marked "tested" using only that party's own decryptions.

| Party | Can work out | How | Evidence |
|---|---|---|---|
| Any payee | The amount of every payment, to within 0.01 cUSDC, and so the catalogue's total income | Refresh before and after each public `Paid` event: the change in its total, divided by its split | tested |
| Any payee | The sum of the other payees' splits (100% minus its own). With three or more payees, all above zero, no single other split; two colluding payees learn the third's in a three-payee table | The public validity bit | tested |
| Artist | Every payment exactly while the advance is being repaid, and its split of each payment afterwards | It reads the rate, the recouped total and its split: change in recouped × 10,000 / rate × 10,000 / split | tested |
| Label | Every payee's total owed, and with the public `Claimed` events each payout | It entered the splits and decrypts total paid in and the remainder | tested |
| Payer | Only what it paid | - | - |
| Anyone | Payee addresses, the label and artist, whether an advance was funded (`AdvanceFunded`, `funded`), how many times the table changed and which checks failed, the number of payment calls (a payment above the payer's balance still counts), when each transaction happened, and amounts at the token's public edges: wrapping USDC into cUSDCMock takes a plaintext amount and unwrapping makes the amount publicly decryptable, so a payer who wraps just before paying, or a payee who unwraps right after claiming, shows the amount by timing | Public chain data | read in source (OpenZeppelin `ERC7984ERC20Wrapper`) |

So the confidentiality is against outsiders, and between payees for each other's exact shares and payouts; it is not against the label, which knows the deal it wrote, and payees learn the catalogue's income.

## Cost and limits (measured)

HCU per call, measured with `lastHCU()` in `test/Cost.t.sol` and `test/Versions.t.sol` on Zama's local stack, which applies the protocol caps (20,000,000 HCU per transaction, 5,000,000 of depth: the values the BSC testnet HCULimit contract returned on 2026-12-26). Gas on the local stack, and for `register` also on a fork of BSC testnet; BSC caps a transaction at 16,777,216 gas (BEP-652, https://docs.bnbchain.org/announce/mendel-bsc/).

| Call | HCU per transaction | HCU depth | Gas (local) | Grows with |
|---|---|---|---|---|
| `pay` | 910,064 | 369,000 | 561,501 | nothing |
| `claim`, co-payee | 3,234,160 | 1,451,000 | 1,150,974 | nothing |
| `claim`, artist (with recoupment) | 5,250,128 | 4,182,000 | 1,261,074 | nothing |
| `claimRecouped` (settles the artist first) | 4,008,096 | 3,305,032 | 857,455 | nothing |
| `settle`, 8 tables | 7,360,288 | 2,054,000 | 832,671 | capped at 8 |
| Worst co-payee claim: a sync, 8 tables folded, the current share and the payout in one call | 10,594,416 | 2,747,000 | 1,698,530 | capped |
| Worst artist claim: the same plus the recoupment | 12,760,384 | 4,751,000 | 2,023,757 | capped |
| Worst label withdrawal: the same for the artist's total | 12,922,352 | 4,751,000 | 1,979,113 | capped |
| `register`, 3 payees | 716,128 | 382,032 | 1,403,699 | payees |
| `register`, 20 payees | 4,201,672 | 757,032 | 5,824,461 | payees |
| `register`, 40 payees | 8,302,312 | 882,032 | 11,795,846 | payees |
| `updateSplits`, 40 payees, with a payment not yet split | 9,706,280 | 1,242,000 | 10,175,689 | payees |
| `updateSplits` replacing a stuck table: 37 payees dropped, 37 added | 8,302,280 | 882,032 | 9,354,225 | payees |
| `cancelCheck` restoring a 40-payee table | 0 | 0 | 1,192,137 | payees |

The deepest call is the artist's worst claim, at 95% of the 5,000,000 depth cap: what it does is fixed by the code (one sync, at most 8 folds, one current share, the clamped recoupment, one transfer), not by any value. The figure was measured with the test token, OpenZeppelin's ERC-7984 0.5.3. The live cUSDCMock is a `ConfidentialWrapper` built on the same file (its `ERC7984.sol` has the same sha256 as ours, per its verified source on Sourcify), whose transfer adds only plaintext pause and block-list checks, so its FHE operations, and so this depth, are the same [read in source]. On the live chain, catalogue 2's artist claim ran exactly this worst case and succeeded (see Testnet).

`register` on a local fork of BSC testnet (`e2e/gas-fork.mjs`, 2026-12-27, current contract, real input proofs from the Zama testnet relayer checked by the chain's own InputVerifier, each transaction sent with a 16,777,216 gas limit; `deploy/fork-register-gas.json`):

| Payees | Gas on the fork | Share of BSC's cap |
|---|---|---|
| 3 | 1,598,073 | 9.5% |
| 16 | 4,624,256 | 27.5% |
| 32 | 8,606,681 | 51.2% |
| 40 | 10,699,400 | 63.7% |

Register gas for 3 payees differs a little between the local stack (1.40M), the fork (1.60M) and the chain (1.60M): the local stack's FHE mocks are cheaper than the chain's executor, while the fork and the chain run the same contracts. Payee limit: 40 (`MAX_PAYEES`), set by gas, not HCU: registering 40 payees used 10.7M gas on the fork and 11.8M locally, against BSC's cap of 16,777,216. The tests require local gas under 15,000,000 for every call they measure. Minimum: 3 payees, every split above zero.

## Tests

    forge test

runs 78 tests in Zama's `@fhevm/forge` local stack: unit (`Recouptide.t.sol`), who can decrypt what and every grant (`Access.t.sol`), what can be worked out (`Inference.t.sol`), custody when the ledger is short (`Custody.t.sol`), conservation fuzzing (`Conservation.t.sol`), many table changes (`Versions.t.sol`) and the cost table (`Cost.t.sol`). `foundry.toml` sets `isolate = true`: each top-level call in a test runs as its own transaction, as on chain; without it, HCU depth adds up across the calls of one test.

### Mutation check

`node scripts/mutate.mjs` plants each bug listed in `mutations/mutations.txt` into the contract, one at a time, runs the suite, and records whether a test failed (`mutations/results.tsv`); `node scripts/mutate.mjs <name> ...` runs only the named ones. The full set takes about two hours: 7,597 s for the 41 planted bugs on a 12-core machine already running other work, so it is the final check, not a development loop. Nine of the planted bugs came from two outside reviews (marked "review").

| Planted bug | What it breaks | Result | Caught by (first tests) |
|---|---|---|---|
| `wrong-min` | recoupment capped by what is left after the last settlement instead of the whole advance | caught | test_paymentsThatStraddleTheAdvance |
| `recoup-after-clear` | no cap at all, so recoupment continues after the advance is cleared | caught | test_addingAPayeeStopsPaymentsUntilRechecked, test_afterTheAdvanceClearsTheArtistGetsItsWholeShare |
| `split-sum-bypassed` | only the rate is checked | caught | test_badUpdateKeepsEarnedSharesAndBlocksPayments, test_forgedCheckResultIsRefused |
| `split-sum-16-bit` | the sum is compared in 16 bits, so it can wrap around to 10,000 | caught | test_splitsThatWrapAround16BitsAreRejected |
| `access-wrong-address` | a payee's split is readable by the artist instead of the payee | caught | test_payeeLearnsEachPaymentsAmount, test_payeeLearnsTheSumOfTheOthersSplits |
| `access-remaining-to-outsider` | the remaining advance is no longer shared with the artist but with the payer | caught | test_everyPartyDecryptsExactlyWhatTheTableAllows |
| `dust-lost` | the rounding remainder is thrown away at each split | caught | test_closeSplitsPaymentsNobodyClaimedYet, test_roundingRemainderIsKeptAndGoesToTheLabelAtClose |
| `double-claim` | what was paid out is not recorded | caught | test_everyPartyDecryptsExactlyWhatTheTableAllows, test_artistCanClaimBeforeTheAdvanceAndStillBeRecoupedAfter |
| `payee-added-without-recheck` | a changed split table takes effect without its check | caught | setUp, test_addingAPayeeStopsPaymentsUntilRechecked |
| `claim-before-distribution` | claim pays from units that do not yet include the latest payment | caught | test_aShortLedgerRecordsOnlyWhatMoved, test_addingAPayeeStopsPaymentsUntilRechecked |
| `check-not-verified` | the check result is accepted without the KMS signature | caught | test_forgedCheckResultIsRefused |
| `label-double-withdraw` | the label's withdrawals are not recorded | caught | test_everyPartyDecryptsExactlyWhatTheTableAllows, test_labelCannotWithdrawRecoupedTwice |
| `old-table-not-settled` | a table change forgets what payees earned under the old table | caught | test_addingAPayeeStopsPaymentsUntilRechecked, test_badUpdateKeepsEarnedSharesAndBlocksPayments |
| `close-skips-sync` (review) | close hands payments nobody has claimed yet to the label as "remainder" | caught | test_closeSplitsPaymentsNobodyClaimedYet |
| `last-claim-to-label` (review) | the label can decrypt each payee's last payout | caught | test_everyGrantTheLedgerMadeIsInTheTable, test_everyPartyDecryptsExactlyWhatTheTableAllows |
| `update-skips-sync` (review) | a table change credits payments made under the old table at the new splits | caught | test_addingAPayeeStopsPaymentsUntilRechecked, test_badUpdateKeepsEarnedSharesAndBlocksPayments |
| `rate-check-dropped` (review) | a recoupment rate above 100% passes the check | caught | test_rateOver100PercentIsRejected |
| `credit-requested-not-moved` (review) | a payment is credited at the requested amount even when the transfer moved zero | caught | test_paymentAboveBalanceMovesAndCreditsNothing |
| `fold-unbounded` | a claim folds every finished table at once and outgrows the caps | caught | test_changes19, test_changes200 |
| `cursor-not-advanced` | folded tables are folded again on the next call | caught | test_addingAPayeeStopsPaymentsUntilRechecked, test_badUpdateKeepsEarnedSharesAndBlocksPayments |
| `settle-ignores-limit` | settle folds more than the caller asked for | caught | test_settleFoldsNoMoreThanTheCallerAsks |
| `cancel-restores-pending` | a cancelled check puts the unchecked table into effect | caught | test_cancelBeforeConfirmationWins, test_onlyTheLabelCancelsAStuckCheck |
| `cancel-without-timeout` | anyone can cancel a check the moment it starts | caught | test_stuckCheckCannotBeCancelledEarly |
| `resubmit-without-timeout` | the label can replace a pending table at once | caught | test_stuckCheckCannotBeCancelledEarly |
| `cancel-keeps-new-payees` | payees added by a cancelled table stay | caught | test_cancelledFirstTableLeavesNothingActive, test_onlyTheLabelCancelsAStuckCheck |
| `two-payees-allowed` | the minimum of three payees is not enforced | caught | test_fewerThanThreePayeesIsRefused |
| `label-reads-splits` | the label is again allowed to decrypt every split | caught | test_everyGrantTheLedgerMadeIsInTheTable, test_everyPartyDecryptsExactlyWhatTheTableAllows |
| `recoup-before-funding` | the artist's earnings from before the advance existed are recouped too | caught | test_lateAdvanceRecoupsOnlyLaterEarnings |
| `rate-not-scaled` | the rate in basis points is applied without dividing by 10,000 | caught | test_artistLearnsEachPaymentWhileRecouping, test_labelCannotWithdrawRecoupedTwice |
| `update-not-label-only` (review) | anyone may replace the split table | caught | test_onlyTheLabelManagesTheCatalogue |
| `intermediate-grant` (review) | the artist is allowed to decrypt an intermediate value no view returns | caught | test_everyGrantTheLedgerMadeIsInTheTable |
| `claim-credits-owed` (review) | a claim records what was owed, not what the token moved | caught | test_aShortLedgerRecordsOnlyWhatMoved |
| `cancel-while-active` (review) | cancelCheck works when no check is pending, reopening closed catalogues | caught | test_cancelIsRefusedWhenNothingIsPending, test_confirmationBeforeCancelWins |
| `zero-split-allowed` | a 0% split passes the check, so three payees can hide a two-payee table | caught | test_zeroSplitIsRejected |
| `rejected-keeps-payees` | payees added by a rejected table stay after the label resubmits | caught | test_resubmittingARejectedTableRemovesThePayeesItAdded |
| `artist-may-be-label` | the label may name itself the artist and recoup a self-paid advance | caught | test_labelCannotBeTheArtist |
| `artist-not-required` | the artist need not be a payee | caught | test_artistMustBeAPayee |
| `cancel-by-anyone` | anyone may cancel a pending check after the timeout and race its confirmation | caught | test_onlyTheLabelCancelsAStuckCheck, test_onlyTheLabelManagesTheCatalogue |
| `fund-blocked-by-payments` | any payment, even a zero one from a stranger, blocks the advance for good | caught | test_aStrangerCannotBlockTheAdvance, test_artistCanClaimBeforeTheAdvanceAndStillBeRecoupedAfter |
| `fund-without-settled-artist` | the advance is funded against a partial artist total | caught | test_fundingWaitsForTheArtistsTotalToBeSettled |
| `cancel-keeps-stale-bit` | after a cancel the check bit of the cancelled table is still shown | caught | test_onlyTheLabelCancelsAStuckCheck |
| `recoup-bound-dropped` | the recoupment product is not clamped, so huge earnings wrap the 64-bit multiply | caught | test_recoupmentStopsGrowingAtTheBoundInsteadOfWrapping |
| `cancel-restores-first` | a cancel restores the first valid table instead of the latest one | caught | test_cancelRestoresTheLatestValidTableNotAnOlderOne |
| `stuck-keeps-payees` | replacing a stuck table keeps the payees it added | caught | test_replacingAStuckTableRemovesThePayeesItAdded |

44 planted bugs, all caught. The first 41 were caught in one run of the whole set (2026-12-26, 7,597 s). The last change to the contract (the clamp on the recoupment product) and the three new tests came after it, so every planted bug that touches those lines, plus the three new ones, was run again on the final code: 9 of 9 caught (`mutations/results-final-affected.tsv`; `mutations/results.tsv` is the full run). One planted bug is left out of the set on purpose: letting a claim add the current table's share before older tables are folded only pays that share earlier, never more in total, because the total owed is recomputed in full on every call, so no test of the requirements can tell the two apart.

## Run it

Requirements: Foundry 1.5.1, Node 22, git, openssl. From a clean checkout:

    git clone <this repo> recouptide && cd recouptide
    ./scripts/setup.sh          # soldeer packages (checksummed) + two OpenZeppelin repos at pinned commits
    forge test                  # all tests
    node scripts/mutate.mjs     # the full mutation check (about two hours)
    cd e2e && npm ci && cd ..   # Zama SDK 3.9.2 and viem 2.58.14, exact versions, no install scripts
    node e2e/keys.mjs           # five throwaway testnet keys in ../keys/keys.json (prints addresses only)
    forge build && node e2e/run.mjs   # the whole testnet run; needs test BNB on the label key
    node e2e/leak-check.mjs     # reads the run back from a public RPC; fails if a confidential figure appears

Executed from a fresh clone of commit f4b0ae4 on 2026-12-27 (Ubuntu 24.04, Foundry 1.5.1, Node 22.23, npm 10.9, no root, on a 12-core machine running other work): `setup.sh` succeeded (5 s); `forge test` passed 78 of 78 in 270 s including the compile (114 s of tests; earlier runs on the same machine took 133 to 172 s, and 618 s when it was busier, so expect a few minutes); `npm ci` installed the locked packages; `node e2e/leak-check.mjs` read the testnet run back and found no confidential figure (9 s); `web/build-vendor.sh` rebuilt both vendored files byte for byte; `node web/tools/page.test.mjs` passed 15 of 15, and 50 of 50 with a fork; with fresh keys from `node e2e/keys.mjs`, `e2e/run.mjs --fork` sent all 11 of its transactions and `e2e/gas-fork.mjs` registered 3, 16, 32 and 40 payees, the last in 10.7M gas. The testnet run itself was made from commit 40f37b7 (see Testnet).

Fork dry runs need no test BNB, only a keys file: run `node e2e/keys.mjs` first (the fork scripts give the keys test BNB on the fork itself). The fork needs an RPC that keeps old state (BNB Chain's own public endpoints prune it within minutes and the fork then fails with "missing trie node"); start `anvil --fork-url https://bsc-testnet-rpc.publicnode.com --port 18545`, then `RPC_URL=http://127.0.0.1:18545 node e2e/run.mjs --fork` and `RPC_URL=http://127.0.0.1:18545 node e2e/gas-fork.mjs`.

The page: `web/build-vendor.sh` builds the two vendored files, the SDK bundle and its encryption worker (it installs `web/tools` itself), then serve `web/` as static files. Headless page test: `node web/tools/node_modules/playwright-core/cli.js install chromium-headless-shell` once, then `node web/tools/page.test.mjs` (add `FORK_RPC=http://127.0.0.1:18545` for the wallet flows). Chromium needs libnss3, libnspr4 and libasound2; on Linux without root, `web/tools/chromium-libs.sh` downloads and unpacks them and prints the `LD_LIBRARY_PATH` to export. If Chromium cannot start, the test says so and exits without failing (set `REQUIRE_BROWSER=1` to fail instead). After a testnet run, `node web/tools/live.test.mjs` reads the live deployment through the page for each role and saves screenshots to `evidence/`.

## Testnet

Deployed and run on BNB Smart Chain testnet (chain 97) on 2026-12-27, 05:38:24 to 05:49:24 UTC, with `forge build && node e2e/run.mjs` from a fresh clone of commit 40f37b7. Record: `deploy/bsc-testnet.json`.

- Ledger: [`0x433bfbf2d27859585adc3379025661615ff7574c`](https://testnet.bscscan.com/address/0x433bfbf2d27859585adc3379025661615ff7574c)
  - Catalogue 1: the worked example, closed at the end of the run.
  - Catalogue 2: open. Payments made, eight split-table changes, the artist's and the producer's shares claimed, the writer's share left unclaimed.
- Token: cUSDCMock [`0xbD875FBC6048461f703691793049Da082CeF9e78`](https://testnet.bscscan.com/address/0xbD875FBC6048461f703691793049Da082CeF9e78), from Zama's registry.
- Throwaway testnet keys: label [`0x67eA80cDB82e6d370E531DCC6ED2Ef29Ff436891`](https://testnet.bscscan.com/address/0x67eA80cDB82e6d370E531DCC6ED2Ef29Ff436891), artist [`0x7690F5188B6aC79e50A5677Da13CCa9B6Dec3Cc3`](https://testnet.bscscan.com/address/0x7690F5188B6aC79e50A5677Da13CCa9B6Dec3Cc3), producer [`0x76009312bD3Ce08D1e3F13e0c69848Ab539BAFF7`](https://testnet.bscscan.com/address/0x76009312bD3Ce08D1e3F13e0c69848Ab539BAFF7), writer [`0x080cc68B5Fa224b5A35BA4FeF935799ce05377Bf`](https://testnet.bscscan.com/address/0x080cc68B5Fa224b5A35BA4FeF935799ce05377Bf), payer [`0x25dE098e8B09F2469225aA25B2234FBC94Ad0a45`](https://testnet.bscscan.com/address/0x25dE098e8B09F2469225aA25B2234FBC94Ad0a45).
- Cost: 56 transactions, 40,123,063 gas, 0.004012 tBNB at 0.1 gwei.

Catalogue 1: the label registers splits of 50 / 30 / 20 with a recoupment rate of 100% of the artist's share, and funds an advance of 1,000. The split check is decrypted publicly by the Zama KMS and confirmed on chain. A payment of 1,500 is split under that table. The label changes the table to 50 / 20 / 30, which is checked and confirmed the same way, and a payment of 2,000 is split under it; the advance clears during this payment. Every payee claims, the label withdraws what was recouped and closes the catalogue.

Catalogue 2: splits of 40 / 35 / 25, advance 400, a payment of 900, then eight table changes alternating 40 / 25 / 35 and 40 / 35 / 25, each confirmed by the KMS and followed by a payment of 50. The artist then claims once. That one call brought its total from table 1 to table 9: eight finished tables folded, the payment not yet split, the current table's share and the recoupment, all on the live token. It is the costliest claim the contract allows and it fit the protocol's caps. The producer claims; the writer only refreshes, so its share is still waiting.

Each party then decrypts its own figures through the KMS, and four reads by the wrong party are refused.

Every transaction:

| Step | From | Gas | Transaction |
|---|---|---|---|
| gas to artist | label | 21,000 | [0x4e1d5c9c…](https://testnet.bscscan.com/tx/0x4e1d5c9c8710e9337948ba18dc529d582fa0fc62467249d7c93faa754cc64988) |
| gas to producer | label | 21,000 | [0x6c0ddd8f…](https://testnet.bscscan.com/tx/0x6c0ddd8ff4d2b7d687e0128748544a9820f28af03c26920d303277a053fa0ac0) |
| gas to writer | label | 21,000 | [0x1bd86ad4…](https://testnet.bscscan.com/tx/0x1bd86ad49c91defe5e9d3175c6752e245ea17ad37d93847b69de26f19bc23e0c) |
| gas to payer | label | 21,000 | [0x9a6aa7a0…](https://testnet.bscscan.com/tx/0x9a6aa7a08a0f526aebc44642c0a8552f8a997bdc775fdcf89e06509ddf2f6a37) |
| deploy Recouptide | label | 3,514,371 | [0x9422e786…](https://testnet.bscscan.com/tx/0x9422e786bd7e79781a4a50f70913d376347786bfd9b70e3400e4b943809a60d7) |
| mint USDCMock to label | label | 52,587 | [0xde0b8dde…](https://testnet.bscscan.com/tx/0xde0b8ddeeffa0338b06857efcf9c3815e37ddf23f4f50778f9de4d101416d372) |
| approve wrapper (label) | label | 46,904 | [0xc1bef992…](https://testnet.bscscan.com/tx/0xc1bef992dbca8d7b5a33411fa724dfc16208e10b7a07f41af4c8d96fbb6be366) |
| wrap into cUSDCMock (label) | label | 349,572 | [0x2c995abb…](https://testnet.bscscan.com/tx/0x2c995abb5bd737085202228fb967f28f8be87cda3ed06b53fc7951199029d196) |
| setOperator ledger (label) | label | 51,210 | [0xb08ea535…](https://testnet.bscscan.com/tx/0xb08ea5357c5b9a5320e5d2cb909e13cc2ab2a4182aa004d5aa85929d62dc2db4) |
| mint USDCMock to payer | payer | 52,587 | [0x61e111f6…](https://testnet.bscscan.com/tx/0x61e111f61e1adeb446338aee9a8b9f2c3b66d26a16a982ac8be16693a64790a5) |
| approve wrapper (payer) | payer | 46,904 | [0xa64c7f18…](https://testnet.bscscan.com/tx/0xa64c7f18249b3331bf6af06c20c87804461660d594b479993264669c6dec22f2) |
| wrap into cUSDCMock (payer) | payer | 349,572 | [0xd8492ab9…](https://testnet.bscscan.com/tx/0xd8492ab9dff316cbbc197102eefff9d725da4bffa3885f2e475010885e101386) |
| setOperator ledger (payer) | payer | 51,210 | [0x24e5439f…](https://testnet.bscscan.com/tx/0x24e5439f0002b52b7913c8c823e0424b782e03628fe57134d2803252ff0c1178) |
| register catalogue | label | 1,598,073 | [0x2411c096…](https://testnet.bscscan.com/tx/0x2411c096518a0c44ab516b738ad07fc53bf88e2bbbb1bd0c3f8e1d58d0c5ae12) |
| fund advance to artist | label | 693,236 | [0x7ee9cf3e…](https://testnet.bscscan.com/tx/0x7ee9cf3ec2e26cddf4611211872477ae91db0ea5493297bc8ce697d197ef417e) |
| confirm split table A (anyone may) | payer | 408,450 | [0xaf9fbcd2…](https://testnet.bscscan.com/tx/0xaf9fbcd2f385999b7cccc6c3631685511aaf5f921ca7ce1fb959c3d8bc7e3184) |
| payment 1 | payer | 735,707 | [0x8c67fa6c…](https://testnet.bscscan.com/tx/0x8c67fa6c1bc8c53f134cbc88faac9d6163cf864ae34d47022a7895ec541daaf9) |
| change split table to B | label | 1,086,317 | [0x194aa145…](https://testnet.bscscan.com/tx/0x194aa145ef26e8b211a92b1f1611789e550dff02e1a4297cab7e9756dc3497b8) |
| confirm split table B (anyone may) | payer | 408,426 | [0xa24747a7…](https://testnet.bscscan.com/tx/0xa24747a7a4ad92ecba3ffe743d5f4a71eee5e34847acd254be83c1265a40988a) |
| payment 2 | payer | 756,106 | [0x34ff1ce2…](https://testnet.bscscan.com/tx/0x34ff1ce2e4c7af7c85e85adb574f057807db2374678d8f70c5775ca0ed49a256) |
| claim (artist) | artist | 1,330,313 | [0xd364dc47…](https://testnet.bscscan.com/tx/0xd364dc47a4780ab9d7128452d46c7f3cbcf0d1749f2d8dae560babd591dac372) |
| claim (producer) | producer | 856,281 | [0x1ace178a…](https://testnet.bscscan.com/tx/0x1ace178abec51cc85ffce278841b48cc5a1bf925c7e99d266592f6027167bd11) |
| claim (writer) | writer | 856,281 | [0x17b6ba75…](https://testnet.bscscan.com/tx/0x17b6ba75092b44a999ffa0e7a7887330725e003f602014b286ee7df0341246a3) |
| label withdraws recouped | label | 973,860 | [0xe062e6b9…](https://testnet.bscscan.com/tx/0xe062e6b9316037ce2b5f7f853f08ce3aeb57cd44328a35dab548c9a4ed972779) |
| close catalogue | label | 230,803 | [0x142e8e5d…](https://testnet.bscscan.com/tx/0x142e8e5d96849171e5c0edf17fd1d4dda9184076d5c64aad3c7049494ec5dbc3) |
| register catalogue 2 | label | 1,580,961 | [0xb0516a22…](https://testnet.bscscan.com/tx/0xb0516a22542d369da4d766e6869333f0442b5a573d749b8e4fab0f392003a10a) |
| fund advance (catalogue 2) | label | 693,224 | [0xe9aeef0c…](https://testnet.bscscan.com/tx/0xe9aeef0c70b2cdc3fcd6bc36fa46815dd37a6af2b775446be41354283e61c1ab) |
| confirm catalogue 2 table 1 (anyone may) | payer | 408,450 | [0x1c692919…](https://testnet.bscscan.com/tx/0x1c6929198ffcb6d118970d8340f023de36d9e9dd7823584d27a7e95405f8e080) |
| payment 1 (catalogue 2) | payer | 710,290 | [0x11810f1b…](https://testnet.bscscan.com/tx/0x11810f1bcd45f648011d825565ace7d8e7f7bf103e744ad26c39eca3b2def1d6) |
| catalogue 2 table change 1 | label | 1,086,305 | [0xadddc91f…](https://testnet.bscscan.com/tx/0xadddc91ffc461d05c878fd14123673511a27d591e5c78cf93e8347f203d89522) |
| confirm catalogue 2 table 2 (anyone may) | payer | 408,414 | [0x6e6bfcd0…](https://testnet.bscscan.com/tx/0x6e6bfcd0a92089f8688488cc4cdf445d46fd9b58c3a5df0fd8ac3bc64ddc7190) |
| payment 2 (catalogue 2) | payer | 756,094 | [0x2c8fe756…](https://testnet.bscscan.com/tx/0x2c8fe756ccc63cd12ee16bccf7a2155e89739954736fe1c06d73c6936f59c9af) |
| catalogue 2 table change 2 | label | 1,086,305 | [0x69cfba10…](https://testnet.bscscan.com/tx/0x69cfba1089e23c2119906cf1d558ef1a3541e72cc31a980554d0256991b2aac7) |
| confirm catalogue 2 table 3 (anyone may) | payer | 408,450 | [0x8bccd4ba…](https://testnet.bscscan.com/tx/0x8bccd4ba3eb917085cf12373424ddc39eaa75e54d8ebd9e4e17d686a7cd5c766) |
| payment 3 (catalogue 2) | payer | 756,106 | [0x60752add…](https://testnet.bscscan.com/tx/0x60752add38db382fe81b2109ac8625398a0207782b91c3be5ad48fa1661b3c64) |
| catalogue 2 table change 3 | label | 1,086,281 | [0x000b0503…](https://testnet.bscscan.com/tx/0x000b05033ef03f75df4390e97c3858970183f2b71654c0e6e15f74cd7cc3b6bf) |
| confirm catalogue 2 table 4 (anyone may) | payer | 408,450 | [0xcee7e2a4…](https://testnet.bscscan.com/tx/0xcee7e2a4377c4e66f31e2a500c402f031ffc3f5dd230e5de8c4810519226af1f) |
| payment 4 (catalogue 2) | payer | 756,106 | [0x468f40f3…](https://testnet.bscscan.com/tx/0x468f40f37ce1ab3b4ef966e1719a353fe52c16bf12c2f1118e272edf386eb9fc) |
| catalogue 2 table change 4 | label | 1,086,329 | [0x18ca0925…](https://testnet.bscscan.com/tx/0x18ca092530f4c4a4791520d1235c7b9aedbcf09dc2eff7ab936103d93c945c96) |
| confirm catalogue 2 table 5 (anyone may) | payer | 408,450 | [0xadafbde7…](https://testnet.bscscan.com/tx/0xadafbde765c7893384e3a87021320fa3b35a1a815ff7f5553c13dd04a16a7af6) |
| payment 5 (catalogue 2) | payer | 756,106 | [0x295e9c6f…](https://testnet.bscscan.com/tx/0x295e9c6f921313b8b8f2cda557d088df04a1e7adc13a32ee56c74b80dc33fa8a) |
| catalogue 2 table change 5 | label | 1,086,317 | [0xf41dc1f2…](https://testnet.bscscan.com/tx/0xf41dc1f270f1caafab8a35e97e349db9545582617e91359ccff961aae7131b9c) |
| confirm catalogue 2 table 6 (anyone may) | payer | 408,438 | [0xeeca0d1a…](https://testnet.bscscan.com/tx/0xeeca0d1a37817302cc37579ffd02027b0aaa7f1b67fbd65b4b6a531741b583bf) |
| payment 6 (catalogue 2) | payer | 756,106 | [0x879e3919…](https://testnet.bscscan.com/tx/0x879e3919e01456c94c23a3e3b580a1db8c89a35b39563f87af9009798f7c36d6) |
| catalogue 2 table change 6 | label | 1,086,305 | [0x9cf941f1…](https://testnet.bscscan.com/tx/0x9cf941f1a03832c04853b6109bcd56303d15a12f2fd3d824603210298b804887) |
| confirm catalogue 2 table 7 (anyone may) | payer | 408,438 | [0x214660d4…](https://testnet.bscscan.com/tx/0x214660d4ebff93a88164a8d2f6de58dcb6667a5ed703f6649da32e5545105237) |
| payment 7 (catalogue 2) | payer | 756,082 | [0xab4c0f41…](https://testnet.bscscan.com/tx/0xab4c0f419d210a4c60f8f5d776c4e362170ff2fd167462aca9505b8f2d94503f) |
| catalogue 2 table change 7 | label | 1,086,329 | [0x0c9b296c…](https://testnet.bscscan.com/tx/0x0c9b296c3e918466bf8c5675dccf90788d053ef431102c82b3d5a9a9ac2c3e4a) |
| confirm catalogue 2 table 8 (anyone may) | payer | 408,462 | [0x02c28ab9…](https://testnet.bscscan.com/tx/0x02c28ab9f60bbe162344a4769fd00b793b3f4cbc398de6d4bcd7e60c484a4acd) |
| payment 8 (catalogue 2) | payer | 756,094 | [0xe6bd8375…](https://testnet.bscscan.com/tx/0xe6bd8375326319114c681115d52d973dc14944fa0266cbc69ccf40ade65074ac) |
| catalogue 2 table change 8 | label | 1,086,317 | [0x5fa7a8b9…](https://testnet.bscscan.com/tx/0x5fa7a8b94b1b3d2e528a60be5e415979e945319d9b37349e5b0cbf54c00f3214) |
| confirm catalogue 2 table 9 (anyone may) | payer | 408,426 | [0x11cb5908…](https://testnet.bscscan.com/tx/0x11cb59089285d1744f444d84080c873e72ab34318979d5389284cdb25c8c3c0d) |
| payment 9 (catalogue 2) | payer | 756,094 | [0xd1e84af9…](https://testnet.bscscan.com/tx/0xd1e84af99b122f32f148c7a3532250c8e4fbafb62568e46fce0506111b3669b2) |
| claim, catalogue 2 (artist: 8 tables folded, recoupment, in one call) | artist | 1,875,762 | [0x95108504…](https://testnet.bscscan.com/tx/0x95108504aa470975880de46163053823dba8e35e154734a42ed1b3410a544a09) |
| claim, catalogue 2 (producer) | producer | 1,401,739 | [0x9a98364e…](https://testnet.bscscan.com/tx/0x9a98364e38fe5beda0d8d58bbd6be828f937108d5be63e8444b396f59b9680aa) |
| refresh, catalogue 2 (writer: left unclaimed) | writer | 913,063 | [0x801d8a8c…](https://testnet.bscscan.com/tx/0x801d8a8c685801725be522c8fdfb476d0c95f6123cf185d53d82cf819b7b4a51) |

Decrypted figures against `e2e/expected.mjs`, a plain integer calculation of the rules that shares no code with the contract (amounts in base units, 6 decimals):

| Figure | Decrypted on chain | Plain calculation | Result |
|---|---|---|---|
| artist split (table B) | 5000 | 5000 | match |
| artist total owed | 750000000 | 750000000 | match |
| artist paid out | 750000000 | 750000000 | match |
| producer split (table B) | 2000 | 2000 | match |
| producer total owed | 850000000 | 850000000 | match |
| producer paid out | 850000000 | 850000000 | match |
| writer split (table B) | 3000 | 3000 | match |
| writer total owed | 900000000 | 900000000 | match |
| writer paid out | 900000000 | 900000000 | match |
| remaining advance (label) | 0 | 0 | match |
| remaining advance (artist) | 0 | 0 | match |
| recouped | 1000000000 | 1000000000 | match |
| label withdrew | 1000000000 | 1000000000 | match |
| total paid in | 3500000000 | 3500000000 | match |
| rounding remainder | 0 | 0 | match |
| remainder handed to the label at close | 0 | 0 | match |
| catalogue closed | 4 | 4 | match |
| catalogue 2: artist claim folded all eight tables in one call | 9 | 9 | match |
| catalogue 2: artist owed | 120000000 | 120000000 | match |
| catalogue 2: artist paid | 120000000 | 120000000 | match |
| catalogue 2: producer owed and paid | 435000000 | 435000000 | match |
| catalogue 2: writer owed (left unclaimed) | 345000000 | 345000000 | match |
| catalogue 2: writer paid so far | 0 | 0 | match |
| catalogue 2: recouped | 400000000 | 400000000 | match |
| catalogue 2: total paid in | 1300000000 | 1300000000 | match |
| artist wallet balance | 4020000000 | 2270000000 | see note |
| producer wallet balance | 2135000000 | 1285000000 | see note |
| writer wallet balance | 1800000000 | 900000000 | see note |
| catalogue 2 still open | 2 | 2 | match |
| producer reading artist's split | refused | refused | match |
| writer reading remaining advance | refused | refused | match |
| payer reading total paid in | refused | refused | match |
| artist reading total paid in | refused | refused | match |

Every ledger figure, in both catalogues, matches. The three wallet-balance rows are not ledger figures: the payee keys were reused from an earlier run on a previous deployment, so their cUSDC wallets already held that run's payouts. The earlier run's record (commit 761ea81, `deploy/bsc-testnet.json`) decrypted them as artist 1,750, producer 850 and writer 900. Adding those gives exactly this run's figures: 1,750 + 2,270 = 4,020, 850 + 1,285 = 2,135, 900 + 900 = 1,800. `e2e/run.mjs` now records each payee's balance before it starts and compares the change.

In tokens:
- Catalogue 1: the artist earned 1,750, of which 1,000 repaid the advance and 750 was paid out; the producer was paid 850 and the writer 900; the label received 1,000.
- Catalogue 2: the artist earned 520, of which 400 repaid the advance and 120 was paid out; the producer was paid 435; the writer is owed 345, unclaimed.

To repeat it with fresh keys: `node e2e/keys.mjs` (it writes the keys to `../keys/keys.json`, beside the checkout; `KEYS=<file>` points the scripts elsewhere), send about 0.03 tBNB to the label key it prints, then `forge build && node e2e/run.mjs`.

A dry run on a local fork of BSC testnet first (2026-12-27, `deploy/fork-dry-run.json`) sent deploy (3,514,371 gas), the round wraps, `register` with 3 payees (1,598,061) and `fundAdvance` (693,200) with real input proofs from the Zama testnet relayer. It stops before `confirmCheck` because the KMS never sees a fork. `RPC_URL=<fork> node e2e/run.mjs --fork` repeats it.

### What an observer of the chain learns from this demo

`node e2e/leak-check.mjs` reads every transaction of the run from a public RPC, as an outsider would. It splits all calldata, values, log topics and log data into 32-byte words and looks for each confidential amount and share (in base units and whole tokens) and every sum of two or three amounts. Output: `deploy/leak-check.txt`. It scanned 5,475 words from 1,063 logs, and none of those values appears.

An observer does learn:
- that a ledger and two catalogues exist, their label, artist and payee addresses, and each catalogue's state;
- how many times each split table changed and that each change passed its check;
- that an advance was funded in each catalogue, but not how much;
- how many payment calls each catalogue received and when, and when each payee claimed;
- the round amounts the label (50,000) and the payer (100,000) wrapped before anything else. Each is far above what was later used, and the leftovers stay in the wallets.

Zama's FHE executor logs each operation with its plaintext scalar operand. In this contract those operands are only constants of the public code: 10,000 basis points, 0 and the recoupment bound. In this demo the confidential recoupment rate happens to be 100%, which is also 10,000, so the check lists 47 such words as explained rather than leaked; they would appear whatever the rate was.

The earlier deployment ([`0x12dbed66…`](https://testnet.bscscan.com/address/0x12dbed669ee4c48c613e9a1966c4466c5a81cd2b)) did not do this. Its label wrapped exactly 1,000 cUSDC just before funding the advance, and its payer exactly 3,500 before paying, so that run's advance and income were readable on the explorer. It is superseded by the run above.

## Web page

`web/index.html` and `web/app.js` are plain files with relative URLs and no build step, so the page works from any path, including https://thebenmeadows.github.io/recouptide/web/ (the walkthrough images load from `../evidence/`, so the repository root must be served). The Zama SDK and viem are bundled once into `web/vendor/zama-sdk.js`, and the SDK's encryption worker into `web/vendor/encrypt.worker.js`, from the exact versions in `e2e/package.json`. Both script tags carry a sha384 `integrity` attribute; the worker is started by the SDK from the same folder, and browsers do not check integrity on workers, so its sha384 is recorded here instead: `sha384-CgjhE9TPK1TPVJSwAS6LbpyEgtAH7hiF9+XhNB9djtQpXFjE5RIf5SDgbjVERdMM`. What it does:

- **Anyone, no wallet:** the page opens on a read-only view of the live deployment, read straight from the chain: each catalogue's state, payees, split-table version and whether it passed its check, payment count and whether an advance was funded; a list of what stays encrypted and who alone can read it; every transaction of the testnet run with an explorer link; and "what each party sees", with screenshots of the label, artist and producer reading the deployed catalogue. Everything below it needs a wallet.
- **Payee:** connect a wallet, sign once, read your split, earned and paid amounts; update or claim.
- **Label:** get test dollars, register a catalogue (splits and rate encrypted in the browser; the page refuses fewer than three payees, a zero split, a table without the artist and splits that do not add up, before sending), fund the advance, submit the split check, change the split table, cancel a pending check, withdraw recouped money, close. The catalogue number comes from the registration's own event.
- **Distributor:** get test dollars, let the ledger move them, pay royalties in (amount encrypted in the browser).
- **Anyone:** settle a payee's total across table changes; the page shows the table version and the connected payee's cursor.

Controls are 16 px or larger, the layout holds at 375 px with every panel open, there is no animation.

Tested headlessly (`web/tools/page.test.mjs`, Chromium via playwright-core 1.66.1, 2026-12-26: 50 checks, 50 passed with `FORK_RPC` set; 15 without it):

- Layout: the pinned bundle loads in light and dark schemes; with every panel open there is no horizontal scroll at 375 px, every input, text area and button computes to 16 px or more, `document.getAnimations()` is empty, no page errors; with no wallet the page says so; a bundle altered by one comment is blocked by its integrity hash.
- Flows, with injected test wallets on a local fork of BSC testnet: the label mints and wraps test dollars, makes the ledger its operator, has a malformed line, a 110% table, a zero split and a table without the artist refused in the page, registers three encrypted splits and the rate (encrypted in the SDK's worker, through the Zama testnet relayer), sees that the split check cannot get a result on a fork and says so, and funds the advance; the payer sees no private panel, gets test dollars and pays 1,500 encrypted; the producer sees only its own panel and claims; the label has a table that leaves a payee out refused, changes the table and adds a payee, is refused a cancel before the timeout, and after a day cancels, which brings back the last valid table and removes the added payee; the payer settles the producer's total up to the current table; the label withdraws recouped money and closes. Each step is checked on chain.
- One test-only shortcut: because the KMS cannot sign the split check for a fork, the test marks the first table as passed by writing its storage slots on the fork before the payment.

Against the live deployment (`web/tools/live.test.mjs`, 2026-12-27: 22 checks, 22 passed): for the label, the artist and the producer, a test wallet holding that role's testnet key connects, signs the one decryption permit, and the page shows what the Zama KMS returned: label 100% rate, 1,000 advance, 0 left, 1,000 recouped, 3,500 paid in; artist 50% split, 750 earned and paid, and the same deal figures; producer 20% split, 850 earned and paid, and no deal panel; the public page shows no private panel. Screenshots at 2x, full page and per panel, are in `evidence/`.

Not tested: a real wallet extension and its prompts, and transactions sent from the page on the live chain (the fork test covers them on a copy of the chain).

## How this differs from what exists

- **COFFER** (this hackathon, https://github.com/GautamBytes/coffer-bnb): the nearest entry. Its classic vault holds encrypted basis-point shares that must total 10,000, authorized by a publicly decrypted validity bit, with versioned amendments and earned claims kept per version; its negotiated rooms derive shares from encrypted minimums, with every contributor approving. Recouptide's split table works in the same family. What COFFER does not do, and Recouptide does: an encrypted advance paid through the ledger and recouped at an encrypted rate from the artist's share only, an exact remainder account so credits always equal inflow, and pull claims that stay bounded however often the table changes. COFFER, unlike Recouptide, makes every contributor approve a split; here the label sets it.
- **CipherOps / RoyaltyLayer** (Sepolia, https://github.com/Shanks239/CipherOps): encrypted royalty shares; it decrypts the sum of the shares publicly instead of one bit, has no advance and no recoupment.
- **0xSplits Recoup** and **The Advance** (Base Sepolia): recoupment in public, every figure readable.
- A corpus of generated sample contracts (Mario-Benedict/fhevm-smart-contract-agent-generator) includes an encrypted one-artist advance with `min`-style recoupment: no splits, no token, no tests. Encrypted recoupment as a formula is not new; the combination above is what this entry adds.

## Limits

- Testnet only and unaudited. The Zama Protocol on BNB Smart Chain is a testnet deployment; mainnet is announced for 2027.
- The label is trusted to enter true splits and rate: the contract checks that every split is above zero, that they add up to 100% and that the rate is at most 100%, not that they match the paper contract. It can re-split future income without the payees' consent, and can stall payments by leaving a table unconfirmed or submitting tables that fail (only the label can cancel a pending check). What each payee can verify about its own pay is listed in [What each payee can check](#what-each-payee-can-check).
- Recoupment counts at most `RECOUP_BOUND` = 2^64 / 10,000 base units (about 1.84 billion cUSDC) of the artist's earnings since funding; the contract clamps there, so the 64-bit product cannot wrap, and earnings past the bound are the artist's alone (`test_recoupmentStopsGrowingAtTheBoundInsteadOfWrapping`). A 128-bit product would remove the bound, but the claim that computes it would exceed the protocol's 5,000,000 HCU depth cap.
- The recouped total shown to the label and the artist moves when the artist claims or refreshes, or the label withdraws; between those calls it can be behind.
- Tokens sent to the ledger by a plain token transfer instead of `pay` are never credited and cannot be recovered. Payee addresses cannot be changed or removed; a lost key strands that share.
- "Earned so far" is a stored value that moves only on `refresh` or `claim` (each a transaction), because a view function cannot compute on ciphertexts.
- Cumulative inflow per catalogue must stay below 2^64 base units (about 18 trillion cUSDC).
- The per-block HCU cap was not checked under load; a busy block can refuse a large transaction (retry in a later block).

## Files

- `src/Recouptide.sol`: the ledger. `src/mocks/ConfidentialTokenMock.sol`: OpenZeppelin ERC-7984 with an open mint, for tests.
- `test/`: the seven suites above, and `Base.t.sol`, the shared setup.
- `mutations/`: the planted bugs and their results. `scripts/`: setup and the mutation runner.
- `e2e/`: the testnet run, the fork gas measurement, the key generator, and the plain calculation the run is checked against (`expected.mjs`).
- `web/`: the page, its vendored SDK bundle and its headless test (`web/tools`).
- `deploy/`: the testnet run (`bsc-testnet.json`), its leak check (`leak-check.txt`), and the fork runs (`fork-dry-run.json`, `fork-register-gas.json`).
- `evidence/`: screenshots of the page against the live deployment, listed in `evidence/SHOTS.md`.

## License

MIT. Author: Benjamin Meadows.
