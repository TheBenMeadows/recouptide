#!/usr/bin/env bash
# Bundle the pinned Zama SDK and viem (versions in e2e/package.json) into one ES module plus the
# SDK's encryption worker, and print their sha384 (index.html pins the first in its integrity attribute). Run from the repository root after
# `cd e2e && npm ci`. esbuild comes from web/tools (its own package.json, exact version).
set -euo pipefail
cd "$(dirname "$0")"
(cd tools && npm ci --ignore-scripts >/dev/null)
NODE_PATH=../e2e/node_modules tools/node_modules/.bin/esbuild src/entry.js --bundle --format=esm --minify \
  --platform=browser --target=es2022 --loader:.wasm=binary --external:node:* --legal-comments=none \
  --outfile=vendor/zama-sdk.js --log-level=warning
# the SDK starts its encryption worker from ./encrypt.worker.js next to its own module; without it,
# encryption runs on the page's main thread and the page stops responding while it works
tools/node_modules/.bin/esbuild ../e2e/node_modules/@zama-fhe/sdk/dist/esm/encrypt.worker.js --bundle --format=esm --minify \
  --platform=browser --target=es2022 --loader:.wasm=binary --external:node:* --legal-comments=none \
  --outfile=vendor/encrypt.worker.js --log-level=warning
echo "zama-sdk.js       sha384-$(openssl dgst -sha384 -binary vendor/zama-sdk.js | openssl base64 -A)"
echo "encrypt.worker.js sha384-$(openssl dgst -sha384 -binary vendor/encrypt.worker.js | openssl base64 -A)"
