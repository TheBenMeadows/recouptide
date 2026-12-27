#!/usr/bin/env bash
# Fetch the pinned dependencies. Soldeer checks its packages against soldeer.lock; the two
# OpenZeppelin repositories are cloned at fixed tags and checked against their commit hashes.
set -euo pipefail
cd "$(dirname "$0")/.."
fetch() { # dir url tag commit
  if [ ! -d "lib/$1" ]; then
    git clone -q --depth 1 --branch "$3" "$2" "lib/$1"
  fi
  got=$(git -C "lib/$1" rev-parse HEAD)
  [ "$got" = "$4" ] || { echo "lib/$1 is at $got, expected $4" >&2; exit 1; }
}
mkdir -p lib
fetch openzeppelin-confidential-contracts https://github.com/OpenZeppelin/openzeppelin-confidential-contracts.git v0.5.3 4a4f6c71f58b75e391899b57e42e3b73d288dfe3
fetch openzeppelin-contracts https://github.com/OpenZeppelin/openzeppelin-contracts.git v5.6.1 5fd1781b1454fd1ef8e722282f86f9293cacf256
forge soldeer install
