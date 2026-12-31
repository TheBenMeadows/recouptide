# Security policy

## Reporting a vulnerability

Report security problems privately through GitHub private vulnerability reporting: open the repository's Security tab and choose "Report a vulnerability". Please do not open a public issue for a security problem.

In scope: the `Recouptide` contract in `src/`, the page in `web/`, and the scripts in `e2e/` and `scripts/`. The contract is deployed on BNB Smart Chain testnet only; it holds no real funds.

## Checks that run

- OpenSSF Scorecard (`.github/workflows/scorecard.yml`) runs weekly and on every push to `main`, and uploads its results to code scanning.
- CodeQL code scanning runs from the repository's default setup.
- Dependabot (`.github/dependabot.yml`) checks the npm lockfiles in `e2e/` and `web/tools/` and the pinned GitHub Actions weekly, with a 7-day cooldown on new releases.
- GitHub secret scanning and push protection are on.

The Solidity dependencies are installed by `scripts/setup.sh` (soldeer packages with checksums in `soldeer.lock`, and two OpenZeppelin repositories at pinned commits). Dependabot does not read soldeer, so those are updated by hand.

## Known, accepted risks

None open. One override is in place: `viem` 2.58.14 pins `ws` 8.23.1, which has denial-of-service advisories (GHSA-25qv-j4h4-x525, GHSA-8862-65x6-997w, GHSA-rx28-c24h-x234, GHSA-w7p6-25gg-jppr). No `viem` release yet pins a fixed `ws`, so both `package.json` files carry an npm `overrides` entry for `ws` 8.23.4. Remove the override once `viem` moves to a fixed `ws`.
