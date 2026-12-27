// The deal terms computed in plain integers, straight from the rules in the README, with no code
// shared with the contract. Each payment is pooled; whole units are pool / 10,000 and the remainder
// waits for the next payment. A payee with split s (basis points) in the table a unit falls under
// earns s base units for it. The advance is recouped from the artist's earnings only:
// min(floor(earnings * rate / 10,000), advance) goes to the label (advance funded before any payment).
// `payments` is a list of { amount, splits }: the table in force when that payment is split.
export function expected({ rate, advance, payments }) {
  let pool = 0n;
  let gross = 0n;
  const earned = {};
  for (const { amount, splits } of payments) {
    gross += amount;
    pool += amount;
    const units = pool / 10_000n;
    pool -= units * 10_000n;
    for (const [n, s] of Object.entries(splits)) earned[n] = (earned[n] ?? 0n) + s * units;
  }
  const cut = (earned.artist * rate) / 10_000n;
  const recouped = cut < advance ? cut : advance;
  const payees = { ...earned, artist: earned.artist - recouped };
  return { payees, earned, remaining: advance - recouped, recouped, gross, remainder: pool };
}
